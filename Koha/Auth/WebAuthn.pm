package Koha::Auth::WebAuthn;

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

use Authen::WebAuthn;
use CBOR::XS        qw( encode_cbor );
use JSON            qw( decode_json );
use List::MoreUtils qw( uniq );
use MIME::Base64    qw( decode_base64url encode_base64url );
use Try::Tiny       qw( catch try );
use URI;

use C4::Context;
use Koha::DateUtils qw( dt_from_string );
use Koha::Exceptions::WebAuthn;
use Koha::WebauthnChallenges;
use Koha::WebauthnCredential;

# Flags of the authenticator data, https://www.w3.org/TR/webauthn-3/#authdata-flags
use constant {
    USER_VERIFIED   => 0x04,
    BACKUP_ELIGIBLE => 0x08,
    BACKED_UP       => 0x10,
    HAS_EXTENSIONS  => 0x80,
};

# Only two kinds of public keys are accepted: P-256, and RSA with 2048 bits and the exponent 65537. Each of
# them can be written in one way only, https://www.w3.org/TR/webauthn-3/#sctn-encoded-credPubKey-examples
my $ES256 = qr/\xa5\x01\x02\x03\x26\x20\x01\x21\x58\x20.{32}\x22\x58\x20.{32}/s;
my $RS256 = qr/\xa4\x01\x03\x03\x39\x01\x00\x20\x59\x01\x00.{256}\x21\x43\x01\x00\x01/s;

=head1 NAME

Koha::Auth::WebAuthn - Passkeys and security keys for the staff interface

=head1 SYNOPSIS

    my $webauthn = Koha::Auth::WebAuthn->new;

    # Add a credential to the account of the logged in user
    my $options    = $webauthn->registration_options( { patron => $patron, session_id => $session->id } );
    my $credential = $webauthn->verify_registration(
        { patron => $patron, session_id => $session->id, response => $response } )->store;

    # Ask for one of the credentials after the password
    my $options    = $webauthn->second_factor_options( { credentials => $credentials, session_id => $session->id } );
    my $credential = $webauthn->verify_second_factor(
        { credentials => $credentials, session_id => $session->id, response => $response } );

    # Ask for any credential instead of a username and password
    my $options    = $webauthn->login_options( { session_id => $session->id } );
    my $credential = $webauthn->verify_login(
        {
            credentials => Koha::WebauthnCredentials->new->filter_by_usable,
            session_id  => $session->id,
            response    => $response,
        }
    );
    my $patron_id = $credential->borrowernumber;

=head1 DESCRIPTION

Prepares the options for I<navigator.credentials> in the browser and verifies what it returns.
Options and responses have the JSON format of L<https://www.w3.org/TR/webauthn-3/>.

The caller decides who the patron is and which credentials are accepted, nothing of this is
read from the response. The signatures are checked by L<Authen::WebAuthn>.

=head1 API

=head2 Class methods

=head3 new

    my $webauthn = Koha::Auth::WebAuthn->new;

A credential is bound to the address of the staff interface. This is always the one in the
system preference I<staffClientBaseURL>, it does not depend on the request.

Throws I<Koha::Exceptions::WebAuthn::Unavailable> if credentials cannot be used. The reason is
I<base_url> if browsers do not support that address: it has to be https with a host name, or
localhost.

=cut

sub new {
    my ($class) = @_;

    my $base_url = URI->new( C4::Context->preference('staffClientBaseURL') // q{} )->canonical;
    my ( $origin, $scheme, $host ) = $base_url =~ m{\A((https?)://([a-z0-9.-]+)(?::\d+)?)(?:/|\z)};

    # An IP address is not a host name: its last part has no letters
    Koha::Exceptions::WebAuthn::Unavailable->throw( reason => 'base_url' )
        unless $host
        && ( $host =~ /(?:\A|\.)localhost\z/ || ( $scheme eq 'https' && $host =~ /[a-z][a-z0-9-]*\z/ ) );

    return bless { rp_id => $host, validator => Authen::WebAuthn->new( origin => $origin, rp_id => $host ) }, $class;
}

=head3 unavailable_reason

    my $reason = Koha::Auth::WebAuthn->unavailable_reason;

Returns the reason if credentials cannot be used, see L</new>, or undef if they can.

=cut

sub unavailable_reason {
    my ($class) = @_;

    return try { $class->new; undef } catch { $_->reason };
}

=head2 Instance methods

=head3 rp_id

    my $rp_id = $webauthn->rp_id;

Returns the host name that credentials are bound to.

=cut

sub rp_id {
    my ($self) = @_;

    return $self->{rp_id};
}

=head3 registration_options

    my $options = $webauthn->registration_options(
        { patron => $patron, session_id => $session_id, [ security_key_only => 1, passwordless => 1 ] } );

Returns the options to add a credential to the account of the patron. If it will be used after the password,
it is enough to touch a security key. With I<passwordless> the authenticator has to check and to remember who
the user is, see L</verify_login>. The browser suggests a security key if I<security_key_only> is set.

=cut

sub registration_options {
    my ( $self, $params ) = @_;
    my $patron            = $params->{patron};
    my $security_key_only = $params->{security_key_only};
    my $knows_the_user    = $params->{passwordless} ? 'required' : 'discouraged';

    return {
        rp   => { id => $self->{rp_id}, name => $self->{rp_id} },
        user => {
            id          => encode_base64url( $patron->borrowernumber ),
            name        => $patron->userid,
            displayName => join( q{ }, grep { $_ } $patron->firstname, $patron->surname ),
        },
        challenge              => Koha::WebauthnChallenges->issue( $params->{session_id} ),
        pubKeyCredParams       => [ map { +{ type => 'public-key', alg => $_ } } -7, -257 ],           # ES256, RS256
        excludeCredentials     => [ map { $_->descriptor } $patron->webauthn_credentials->as_list ],
        authenticatorSelection => {
            residentKey      => $knows_the_user,
            userVerification => $knows_the_user,
            ( $security_key_only ? ( authenticatorAttachment => 'cross-platform' ) : () ),
        },
        ( $security_key_only ? ( hints => ['security-key'] ) : () ),
        attestation => 'none',
    };
}

=head3 verify_registration

    my $credential = $webauthn->verify_registration(
        { patron => $patron, session_id => $session_id, response => $response, [ passwordless => 1 ] } );

Returns a new I<Koha::WebauthnCredential> of the patron, it is not stored yet. With I<passwordless> it can be
used to log in without a password if the authenticator has checked the user. Otherwise somebody who finds a
security key without a PIN could set one and use it.
Throws I<Koha::Exceptions::WebAuthn::VerificationFailed>.

=cut

sub verify_registration {
    my ( $self, $params ) = @_;

    return try {
        my $response           = $params->{response}->{response};
        my $challenge          = _redeem_challenge( $response, $params->{session_id} );
        my $authenticator_data = _decode( $response, 'authenticatorData' );
        die "The authenticator data is too short\n" if length $authenticator_data < 55;

        my ( $rp_id_hash, $flags, $sign_count, $aaguid, $credential_id, $rest ) =
            unpack( 'a32 C N a16 n/a a*', $authenticator_data );
        _check_backup_flags($flags);

        die "The credential ID is too long\n" if length $credential_id > 1023;
        my ($public_key) = $rest =~ /\A($ES256|$RS256)/ or die "Not an ES256 or RS256 public key\n";

        # Extensions follow the public key. Browsers add them unasked and Koha does not need them.
        $authenticator_data = pack 'a32 C N a16 n/a* a*',
            $rp_id_hash, $flags & ~HAS_EXTENSIONS, $sign_count, $aaguid, $credential_id, $public_key;

        # Authen::WebAuthn reads the authenticator data from an attestation object. The one from the
        # browser is not used: CBOR::XS decodes it, and creates Perl objects if the data tells it to.
        # There is nothing else in it that Koha needs, it does not use the attestation.
        $self->{validator}->validate_registration(
            challenge_b64          => $challenge,
            client_data_json_b64   => $response->{clientDataJSON},
            attestation_object_b64 =>
                encode_base64url( encode_cbor( { fmt => 'none', attStmt => {}, authData => $authenticator_data } ) ),
        );

        Koha::WebauthnCredential->new(
            {
                borrowernumber  => $params->{patron}->borrowernumber,
                passwordless    => $params->{passwordless} && $flags & USER_VERIFIED ? 1 : 0,
                credential_id   => $credential_id,
                public_key      => $public_key,
                rp_id           => $self->{rp_id},
                sign_count      => $sign_count,
                backup_eligible => $flags & BACKUP_ELIGIBLE ? 1 : 0,
                transports      => join(
                    q{,},
                    uniq grep { /\A(?:ble|hybrid|internal|nfc|smart-card|usb)\z/ } @{ $response->{transports} // [] }
                ),
            }
        );
    } catch {

        # One line: this goes to the log and can contain text from the browser
        Koha::Exceptions::WebAuthn::VerificationFailed->throw( error => join( q{ }, split ) );
    };
}

=head3 second_factor_options

    my $options = $webauthn->second_factor_options(
        { credentials => $credentials, session_id => $session_id } );

Returns the options to ask for one of the credentials, a I<Koha::WebauthnCredentials> object.
The password is already known to be correct, so it is enough to touch a security key.

=cut

sub second_factor_options {
    my ( $self, $params ) = @_;

    return {
        rpId             => $self->{rp_id},
        challenge        => Koha::WebauthnChallenges->issue( $params->{session_id} ),
        allowCredentials => [ map { $_->descriptor } $params->{credentials}->as_list ],
        userVerification => 'discouraged',
    };
}

=head3 verify_second_factor

    my $credential = $webauthn->verify_second_factor(
        { credentials => $credentials, session_id => $session_id, response => $response } );

Returns the one of the credentials that has been used.
Throws I<Koha::Exceptions::WebAuthn::VerificationFailed>.

=cut

sub verify_second_factor {
    my ( $self, $params ) = @_;

    return $self->_verify_assertion($params);
}

=head3 login_options

    my $options = $webauthn->login_options( { session_id => $session_id } );

Returns the options to log in without a username and password. The browser finds out which credentials
there are. The authenticator has to check who uses it, with a PIN, a fingerprint or a face.

=cut

sub login_options {
    my ( $self, $params ) = @_;

    return {
        rpId             => $self->{rp_id},
        challenge        => Koha::WebauthnChallenges->issue( $params->{session_id} ),
        allowCredentials => [],
        userVerification => 'required',
    };
}

=head3 verify_login

    my $credential = $webauthn->verify_login(
        { credentials => $credentials, session_id => $session_id, response => $response } );

Returns the one of the credentials that has been used, its owner is the user. Only those that were added
for a login without a password are accepted.
Throws I<Koha::Exceptions::WebAuthn::VerificationFailed>.

=cut

sub verify_login {
    my ( $self, $params ) = @_;

    return $self->_verify_assertion(
        {
            %{$params},
            credentials  => $params->{credentials}->search( { passwordless => 1 } ),
            passwordless => 1,
        }
    );
}

=head2 Internal methods

=head3 _verify_assertion

Verifies what I<navigator.credentials.get> has returned.

=cut

sub _verify_assertion {
    my ( $self, $params ) = @_;

    return try {
        my $response           = $params->{response}->{response};
        my $challenge          = _redeem_challenge( $response, $params->{session_id} );
        my $authenticator_data = _decode( $response, 'authenticatorData' );

        # The hash of the host name, the flags and the counter. Koha does not ask for extensions.
        die "Unexpected length of the authenticator data\n" unless length $authenticator_data == 37;
        my $flags = unpack 'x32 C', $authenticator_data;
        _check_backup_flags($flags);

        my $credential_id = _decode( $params->{response}, 'id' );
        my $credential    = $params->{credentials}->search( { credential_id => $credential_id } )->single
            or die "Not one of the accepted credentials\n";

        # Security keys do not always tell who the user is, some versions of Safari return an empty string then
        my $user_handle = $response->{userHandle} // q{};
        die "The authenticator has not checked or not told who the user is\n"
            if $params->{passwordless} && !( $flags & USER_VERIFIED && length $user_handle );
        die "The credential belongs to another user\n"
            if length $user_handle && $user_handle ne encode_base64url( $credential->borrowernumber );
        die "The backup eligibility has changed\n"
            if $credential->backup_eligible != ( $flags & BACKUP_ELIGIBLE ? 1 : 0 );

        my $result = $self->{validator}->validate_assertion(
            challenge_b64          => $challenge,
            credential_pubkey_b64  => encode_base64url( $credential->public_key ),
            stored_sign_count      => $credential->sign_count,
            client_data_json_b64   => $response->{clientDataJSON},
            authenticator_data_b64 => $response->{authenticatorData},
            signature_b64          => $response->{signature} // q{},
        );

        $credential->set( { sign_count => $result->{signature_count}, last_used_date => dt_from_string } )->store;
    } catch {

        # One line: this goes to the log and can contain text from the browser
        Koha::Exceptions::WebAuthn::VerificationFailed->throw( error => join( q{ }, split ) );
    };
}

=head3 _decode

Returns the bytes of a part of the response.

=cut

sub _decode {
    my ( $response, $part ) = @_;

    die "There is no $part in the response\n" unless $response->{$part};

    return decode_base64url( $response->{$part} );
}

=head3 _redeem_challenge

Returns the challenge of the response. It can be used only once, also if the rest of the response
is not valid.

=cut

sub _redeem_challenge {
    my ( $response, $session_id ) = @_;

    my $client_data = decode_json( _decode( $response, 'clientDataJSON' ) );
    my $challenge   = $client_data->{challenge} // q{};

    die "Not a pending challenge of this session\n"
        unless Koha::WebauthnChallenges->redeem( $challenge, $session_id );
    die "The page was embedded in another site\n" if $client_data->{crossOrigin} || exists $client_data->{topOrigin};

    return $challenge;
}

=head3 _check_backup_flags

Only a credential that is eligible for a backup can be backed up.

=cut

sub _check_backup_flags {
    my ($flags) = @_;

    die "The credential is backed up, but not eligible for it\n"
        if $flags & BACKED_UP && !( $flags & BACKUP_ELIGIBLE );
}

1;
