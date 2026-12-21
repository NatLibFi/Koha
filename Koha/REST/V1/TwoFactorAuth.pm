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

use Bytes::Random::Secure;

=head1 NAME

Koha::REST::V1::TwoFactorAuth

=head1 API

=head2 Methods

=head3 send_otp_token

Will send an email with the OTP token needed to complete the second authentication step.

=cut

sub send_otp_token {

    my $c = shift->openapi->valid_input or return;

    return $c->_send_email_code('login');
}

=head3 _send_email_code

Check email availability and the resend delay for both login and
registration. Only registration has a separate response for a missing
email address.

=cut

sub _send_email_code {
    my ( $c, $purpose ) = @_;

    unless ( C4::Context->preference('TwoFactorAuthenticationEmailFallback') ) {
        return $c->render( status => 403, openapi => { error => 'email_fallback_disabled' } );
    }

    my $session = $c->stash('koha.session');
    return $c->render( status => 400, openapi => { error => 'session_required' } )
        unless $session;
    if ( Koha::Auth::TwoFactorAuth->email_cooldown_remaining($session) ) {
        return $c->render( status => 429, openapi => { error => 'too_many_requests' } );
    }

    my $patron = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );
    if ( $purpose eq 'login' && !$patron->two_factor_policy->accepts_code ) {
        return $c->render( status => 403, openapi => { error => 'code_not_accepted' } );
    }
    return $c->render( status => 400, openapi => { error => 'no_email' } )
        if $purpose eq 'registration' && !$patron->notice_email_address;

    return try {
        return $c->render( status => 400, openapi => { error => 'email_not_sent' } )
            unless Koha::Auth::TwoFactorAuth->send_email_code( $session, $patron, $purpose );
        return $c->render( status => 200, openapi => {} );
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

The email fallback must be enabled.

=cut

sub email_registration {

    my $c = shift->openapi->valid_input or return;
    return $c->_send_email_code('registration');
}

=head3 email_verification

Enable two-factor authentication after verifying the emailed code.

=cut

sub email_verification {

    my $c = shift->openapi->valid_input or return;

    unless ( C4::Context->preference('TwoFactorAuthenticationEmailFallback') ) {
        return $c->render(
            status  => 403,
            openapi => { error => 'email_fallback_disabled' }
        );
    }

    my $session = $c->stash('koha.session');
    my $patron  = Koha::Patrons->find( $c->stash('koha.user')->borrowernumber );

    return try {
        my $verified = Koha::Auth::TwoFactorAuth->verify_email_code(
            $session, $patron, 'registration',
            scalar $c->param('pin_code')
        );
        return $c->render( status => 400, openapi => { error => 'no_pending_registration' } )
            unless defined $verified;
        return $c->render( status => 400, openapi => { error => "Invalid pin" } )
            unless $verified;

        # Email enrolment still needs a private base32 secret for the two-factor account.
        my $secret32 =
            Bytes::Random::Secure->new( NonBlocking => 1 )->string_from( 'abcdefghijklmnopqrstuvwxyz234567', 32 );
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
