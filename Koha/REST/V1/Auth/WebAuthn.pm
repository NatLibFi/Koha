package Koha::REST::V1::Auth::WebAuthn;

# This file is part of Koha.
#
# Koha is free software; you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 3 of the License, or
# (at your option) any later version.
#
# Koha is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Koha; if not, see <https://www.gnu.org/licenses>.

use Modern::Perl;

use Mojo::Base 'Mojolicious::Controller';

use Try::Tiny qw( catch try );

use C4::Context;
use C4::Log qw( logaction );
use Koha::Auth::WebAuthn;
use Koha::Database;
use Koha::Exceptions::Object;
use Koha::Exceptions::WebAuthn;
use Koha::Logger;
use Koha::Patrons;
use Koha::Policy::Patrons::TwoFactorAuth;
use Koha::WebauthnCredentials;

=head1 NAME

Koha::REST::V1::Auth::WebAuthn - Controller for passkeys and security keys

=head1 DESCRIPTION

A key is always added to the account of the logged in user, see I<authenticate_api_request> in
L<Koha::REST::V1::Auth>. These routes never log anybody in, this is what L<C4::Auth/checkauth> does.

=head1 API

=head2 Methods

=head3 registration

Returns the options for I<navigator.credentials.create> in the browser.

=cut

sub registration {
    my $c = shift->openapi->valid_input or return;

    my $session = _recent_session($c) or return;

    my $patron = $c->stash('koha.user');

    return try {
        my $options = Koha::Auth::WebAuthn->new->registration_options(
            {
                patron            => $patron,
                session_id        => $session->id,
                security_key_only => !$patron->two_factor_policy->is_met_by('passkey'),
                passwordless      => _passwordless($c),
            }
        );
        return $c->render( status => 200, openapi => $options );
    } catch {
        _render_exception( $c, $_ );
    };
}

=head3 verification

Verifies what I<navigator.credentials.create> has returned and adds the key to the account.

=cut

sub verification {
    my $c = shift->openapi->valid_input or return;

    my $session = _recent_session($c) or return;
    my $body    = $c->req->json;

    return try {

        # This uses the challenge. It is not part of the transaction, a rollback must not bring it back.
        my $credential = Koha::Auth::WebAuthn->new->verify_registration(
            {
                patron       => $c->stash('koha.user'),
                session_id   => $session->id,
                response     => $body->{credential},
                passwordless => _passwordless($c),
            }
        );
        $credential->nickname( $body->{nickname} );

        my $patron = _add_credential( $credential, $session->param('2FA-method') );

        # The key has been saved. A notice failure must not invite a second registration.
        try {
            $patron->queue_notice(
                {
                    letter_params => {
                        module      => 'members',
                        letter_code => '2FA_ADD_KEY',
                        branchcode  => $patron->branchcode,
                        lang        => $patron->lang,
                        tables      => {
                            branches  => $patron->branchcode,
                            borrowers => $patron->id
                        },
                    },
                    message_transports => ['email'],
                }
            ) if $patron->notice_email_address;
        } catch {
            Koha::Logger->get( { interface => 'api' } )
                ->warn( 'Could not queue 2FA_ADD_KEY for patron ' . $patron->id . ": $_" );
        };

        return $c->render_resource_deleted;
    } catch {
        _render_exception( $c, $_ );
    };
}

=head3 authentication

Returns the options for I<navigator.credentials.get> in the browser, to log in without a username and
password. The user is not known yet, so they are the same for everybody. They can only be used with the
session cookie of the login page.

=cut

sub authentication {
    my $c = shift->openapi->valid_input or return;

    my ($session_id) = ( $c->cookie('CGISESSID') // q{} ) =~ /\A([0-9a-f]{32})\z/;

    return $c->render(
        status  => 403,
        openapi => { error => 'Keys cannot be used to log in without a password', error_code => 'unavailable' }
    ) unless $session_id && Koha::Policy::Patrons::TwoFactorAuth->is_passkey_login_available;

    return try {
        my $options = Koha::Auth::WebAuthn->new->login_options( { session_id => $session_id } );
        return $c->render( status => 200, openapi => $options );
    } catch {
        $c->unhandled_exception($_);
    };
}

=head2 Internal methods

=head3 _add_credential

    my $patron = _add_credential( $credential, $used_method );

Stores the key and returns its owner.

The patron is locked: two logins with only the password must not both add the first key.

=cut

sub _add_credential {
    my ( $credential, $used_method ) = @_;

    return Koha::Database->new->schema->txn_do(
        sub {
            my $patron = Koha::Patrons->find( $credential->borrowernumber, { for => 'update' } );

            Koha::Exceptions::WebAuthn::NotAllowed->throw
                unless $patron->two_factor_policy( { used_method => $used_method } )->can_add( $credential->method );
            Koha::Exceptions::Object::DuplicateID->throw
                if Koha::WebauthnCredentials->search( { credential_id => $credential->credential_id } )->count;

            $credential->store;
            $patron->auth_method('two-factor')->store;
            logaction( 'MEMBERS', 'ADD 2FA KEY', $patron->id, $credential->log_info )
                if C4::Context->preference('BorrowersLog');

            return $patron;
        }
    );
}

=head3 _passwordless

Check the staff member's choice and the library setting at both steps. If the library turns the
option off while the browser is open, the new key can still be used after the password.

=cut

sub _passwordless {
    my ($c) = @_;

    return $c->req->json->{passwordless} && Koha::Policy::Patrons::TwoFactorAuth->is_passkey_login_available;
}

=head3 _recent_session

Returns the session if the user has logged in recently, or renders an error. There is no session
with Basic authentication or OAuth.

=cut

sub _recent_session {
    my ($c) = @_;

    my $session = $c->stash('koha.session');
    return $session if Koha::Policy::Patrons::TwoFactorAuth->is_recent_login($session);

    $c->render( status => 401, openapi => { error => 'Log in again to add a key', error_code => 'login_required' } );
    return;
}

=head3 _render_exception

Only the log tells why a response of the browser was refused.

=cut

sub _render_exception {
    my ( $c, $exception ) = @_;

    my %errors = (
        'Koha::Exceptions::WebAuthn::Unavailable' => [ 403, 'Keys cannot be used on this server', 'unavailable' ],
        'Koha::Exceptions::WebAuthn::NotAllowed'  => [ 403, 'This kind of key cannot be added',   'not_allowed' ],
        'Koha::Exceptions::WebAuthn::VerificationFailed' =>
            [ 400, 'The response of the key is not valid', 'verification_failed' ],
        'Koha::Exceptions::Object::DuplicateID' => [ 409, 'The key has already been added', 'already_added' ],
    );
    my $error = $errors{ ref $exception } or return $c->unhandled_exception($exception);

    Koha::Logger->get( { interface => 'api' } )->warn("Key not added: $exception");

    my ( $status, $message, $error_code ) = @{$error};
    return $c->render( status => $status, openapi => { error => $message, error_code => $error_code } );
}

1;
