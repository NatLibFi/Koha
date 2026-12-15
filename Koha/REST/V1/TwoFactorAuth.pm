package Koha::REST::V1::TwoFactorAuth;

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
use Try::Tiny;

use C4::Letters qw( GetPreparedLetter );

=head1 NAME

Koha::REST::V1::TwoFactorAuth

=head1 API

=head2 Methods

=head3 send_otp_token

Will send an email with the OTP token needed to complete the second authentication step.

=cut

sub send_otp_token {

    my $c = shift->openapi->valid_input or return;

    unless ( C4::Context->preference('TwoFactorAuthenticationEmailFallback') ) {
        return $c->render(
            status  => 403,
            openapi => { error => 'email_fallback_disabled' }
        );
    }

    my $session = $c->stash('koha.session');
    if ( Koha::Auth::TwoFactorAuth->email_cooldown_remaining($session) ) {
        return $c->render( status => 429, openapi => { error => 'too_many_requests' } );
    }

    my $patron = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );
    unless ( $patron->two_factor_policy->accepts_code ) {
        return $c->render( status => 403, openapi => { error => 'code_not_accepted' } );
    }

    return try {

        my $code   = Koha::Auth::TwoFactorAuth->new( { patron => $patron } )->code;
        my $letter = C4::Letters::GetPreparedLetter(
            module      => 'members',
            letter_code => '2FA_OTP_TOKEN',
            branchcode  => $patron->branchcode,
            substitute  => { otp_token => $code },
            tables      => {
                borrowers => $patron->unblessed,
            }
        );
        my $message_id = C4::Letters::EnqueueLetter(
            {
                letter                 => $letter,
                borrowernumber         => $patron->borrowernumber,
                message_transport_type => 'email'
            }
        );
        C4::Letters::SendQueuedMessages( { message_id => $message_id } ) if $message_id;

        my $message = C4::Letters::GetMessage($message_id);

        if ( $message->{status} eq 'sent' ) {
            Koha::Auth::TwoFactorAuth->record_email_sent($session) if $session;
            return $c->render( status => 200, openapi => {} );
        } elsif ( $message->{status} eq 'failed' ) {
            return $c->render( status => 400, openapi => { error => 'email_not_sent' } );
        }
    } catch {
        $c->unhandled_exception($_);
    };

}

=head3 registration

Ask for a registration secret. It will return a QR code image and a secret32.

The secret must be sent back to the server with the pin code for the verification step.

=cut

sub registration {

    my $c = shift->openapi->valid_input or return;

    my $patron = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );

    return try {
        my $secret = Koha::AuthUtils::generate_salt( 'weak', 16 );
        my $auth   = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret => $secret } );

        my $response = {
            issuer   => Encode::decode_utf8( $auth->issuer ),
            key_id   => Encode::decode_utf8( $auth->key_id ),
            qr_code  => $auth->qr_code,
            secret32 => $auth->secret32,

            # IMPORTANT: get secret32 after qr_code call !
        };
        $auth->clear;

        return $c->render( status => 201, openapi => $response );
    } catch {
        $c->unhandled_exception($_);
    };

}

=head3 verification

Verify the registration, get the pin code and the secret retrieved from the registration.

The 2FA_ENABLE notice will be generated if the pin code is correct, and the patron will have their two-factor authentication setup completed.

=cut

sub verification {

    my $c = shift->openapi->valid_input or return;

    my $patron = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );

    return try {

        my $pin_code = $c->param('pin_code');
        my $secret32 = $c->param('secret32');

        my $auth = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret32 => $secret32 } );

        my $verified = $auth->verify(
            $pin_code,
            undef,    # range (default to 1 or mfa_range in koha-conf.xml)
            $secret32,
            undef,    # timestamp (defaults to now)
            30,       # interval (default 30)
        );

        unless ($verified) {
            return $c->render(
                status  => 400,
                openapi => { error => "Invalid pin" }
            );
        }

        _enable_2fa( $patron, $secret32 );

        return $c->render_resource_deleted;
    } catch {
        $c->unhandled_exception($_);
    };

}

=head3 email_registration

Start a registration that delivers the codes by email instead of an authenticator app.

A secret is generated and kept server side in the session (it is never sent to the browser),
and a code derived from it is emailed to the patron. The email fallback must be enabled.

=cut

sub email_registration {

    my $c = shift->openapi->valid_input or return;

    unless ( C4::Context->preference('TwoFactorAuthenticationEmailFallback') ) {
        return $c->render(
            status  => 403,
            openapi => { error => 'email_fallback_disabled' }
        );
    }

    my $session = $c->stash('koha.session');
    return $c->render( status => 400, openapi => { error => 'session_required' } )
        unless $session;

    if ( Koha::Auth::TwoFactorAuth->email_cooldown_remaining($session) ) {
        return $c->render( status => 429, openapi => { error => 'too_many_requests' } );
    }

    my $patron = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );

    return $c->render( status => 400, openapi => { error => 'no_email' } )
        unless $patron->notice_email_address;

    return try {
        my $secret   = Koha::AuthUtils::generate_salt( 'weak', 16 );
        my $auth     = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret => $secret } );
        my $code     = $auth->code;
        my $secret32 = $auth->secret32;    # set by the call to code
        $auth->clear;

        my $letter = C4::Letters::GetPreparedLetter(
            module      => 'members',
            letter_code => '2FA_OTP_TOKEN',
            branchcode  => $patron->branchcode,
            substitute  => { otp_token => $code },
            tables      => {
                borrowers => $patron->unblessed,
            }
        );
        my $message_id = C4::Letters::EnqueueLetter(
            {
                letter                 => $letter,
                borrowernumber         => $patron->borrowernumber,
                message_transport_type => 'email'
            }
        );
        C4::Letters::SendQueuedMessages( { message_id => $message_id } ) if $message_id;

        my $message = C4::Letters::GetMessage($message_id);
        unless ( $message && $message->{status} eq 'sent' ) {
            return $c->render( status => 400, openapi => { error => 'email_not_sent' } );
        }

        # Only remember the secret once the code has been sent
        $session->param( 'pending-email-2FA-secret32', $secret32 );
        Koha::Auth::TwoFactorAuth->record_email_sent($session);

        return $c->render( status => 200, openapi => {} );
    } catch {
        $c->unhandled_exception($_);
    };

}

=head3 email_verification

Verify the code emailed by email_registration. On success the pending secret is stored on the
patron and two-factor authentication is enabled.

=cut

sub email_verification {

    my $c = shift->openapi->valid_input or return;

    unless ( C4::Context->preference('TwoFactorAuthenticationEmailFallback') ) {
        return $c->render(
            status  => 403,
            openapi => { error => 'email_fallback_disabled' }
        );
    }

    my $session  = $c->stash('koha.session');
    my $secret32 = $session && $session->param('pending-email-2FA-secret32');
    return $c->render( status => 400, openapi => { error => 'no_pending_registration' } )
        unless $secret32;

    my $patron = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );

    return try {
        my $auth     = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret32 => $secret32 } );
        my $verified = $auth->verify( scalar $c->param('pin_code'), undef, $secret32, undef, 30 );
        $auth->clear;

        return $c->render( status => 400, openapi => { error => "Invalid pin" } )
            unless $verified;

        $session->clear( ['pending-email-2FA-secret32'] );
        $session->flush;

        _enable_2fa( $patron, $secret32 );

        return $c->render_resource_deleted;
    } catch {
        $c->unhandled_exception($_);
    };

}

=head3 _enable_2fa

    _enable_2fa( $patron, $secret32 );

Store the secret, switch the patron to two-factor authentication and queue the 2FA_ENABLE notice.

=cut

sub _enable_2fa {
    my ( $patron, $secret32 ) = @_;

    # FIXME Generate a (new?) secret
    $patron->encode_secret($secret32);
    $patron->auth_method('two-factor')->store;
    if ( $patron->notice_email_address ) {
        $patron->queue_notice(
            {
                letter_params => {
                    module      => 'members',
                    letter_code => '2FA_ENABLE',
                    branchcode  => $patron->branchcode,
                    lang        => $patron->lang,
                    tables      => {
                        branches  => $patron->branchcode,
                        borrowers => $patron->id
                    },
                },
                message_transports => ['email'],
            }
        );
    }
}

1;
