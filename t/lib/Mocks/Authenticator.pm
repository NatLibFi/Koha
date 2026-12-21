package t::lib::Mocks::Authenticator;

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

use CBOR::XS qw( encode_cbor );
use Crypt::PK::ECC;
use Crypt::PK::RSA;
use Digest::SHA  qw( sha256 );
use JSON         qw( encode_json );
use MIME::Base64 qw( decode_base64url encode_base64url );
use URI;

use C4::Context;
use Koha::Auth::WebAuthn;

my %FLAGS = ( user_present => 0x01, user_verified => 0x04, backup_eligible => 0x08, backed_up => 0x10 );

=head1 NAME

t::lib::Mocks::Authenticator - A security key and the browser it is used with

=head1 SYNOPSIS

    my $authenticator = t::lib::Mocks::Authenticator->new;

    # What navigator.credentials.create() and navigator.credentials.get() return
    my $response = $authenticator->create( $webauthn->registration_options(...) );
    my $response = $authenticator->get( $webauthn->second_factor_options(...) );

    # A response that has to be refused
    my $response = $authenticator->get( $options, { origin => 'https://evil.example.org' } );

    # A patron who already uses the key, also without a password
    my $credential = $authenticator->register($patron);

=head1 DESCRIPTION

Keys and signatures are real. Everything that L</new> accepts can also be changed for a single response:

=over 4

=item I<algorithm>: ES256 or RS256

=item I<id>: credential ID

=item I<origin>: address of the page, by default the staff interface

=item I<rp_id>: host name that is signed, by default the one in the options

=item I<user_present>, I<user_verified>, I<backup_eligible>, I<backed_up>: flags, or all of them in I<flags>

=item I<sign_count>: goes up with every signature unless it is 0

=item I<transports>: how the key is connected

=item I<user_handle>: whose key it is

=item I<client_data>: more values for clientDataJSON

=item I<public_key>: bytes to send instead of the public key

=item I<extensions>: hashref of authenticator extensions

=back

=head1 API

=head2 Class methods

=head3 http_origin

Build a plain HTTP origin for tests that distinguish local development
hosts from staff sites that require HTTPS. The authority may include a port.

=cut

sub http_origin {
    my ( $class, $authority ) = @_;
    my $uri = URI->new('http:');
    $uri->authority($authority);
    return $uri->as_string;
}

=head3 new

=cut

sub new {
    my ( $class, $params ) = @_;

    my $self = bless {
        algorithm       => 'ES256',
        id              => encode_base64url( join q{}, map { chr int rand 256 } 1 .. 32 ),
        origin          => C4::Context->preference('staffClientBaseURL'),
        user_present    => 1,
        user_verified   => 1,
        backup_eligible => 0,
        backed_up       => 0,
        sign_count      => 0,
        transports      => ['usb'],
        %{ $params // {} },
    }, $class;

    if ( $self->{algorithm} eq 'ES256' ) {
        $self->{key} = Crypt::PK::ECC->new;
        $self->{key}->generate_key('secp256r1');
    } else {
        $self->{key} = Crypt::PK::RSA->new;
        $self->{key}->generate_key( 256, 65537 );
    }

    return $self;
}

=head2 Instance methods

=head3 create

=cut

sub create {
    my ( $self, $options, $changes ) = @_;
    $self->{user_handle} = $options->{user}->{id};
    my $response = { %{$self}, rp_id => $options->{rp}->{id}, %{ $changes // {} } };

    my $attested_credential =
          ( "\0" x 16 )
        . pack( 'n/a*', decode_base64url( $response->{id} ) )
        . ( $response->{public_key} // $self->_public_key );

    return {
        type     => 'public-key',
        id       => $response->{id},
        response => {
            clientDataJSON    => _client_data( 'webauthn.create', $options, $response ),
            authenticatorData => encode_base64url( _authenticator_data( $response, $attested_credential ) ),
            transports        => $response->{transports},
        },
    };
}

=head3 get

=cut

sub get {
    my ( $self, $options, $changes ) = @_;
    $self->{sign_count}++ if $self->{sign_count};
    my $response = { %{$self}, rp_id => $options->{rpId}, %{ $changes // {} } };

    my $client_data        = _client_data( 'webauthn.get', $options, $response );
    my $authenticator_data = _authenticator_data($response);
    my @padding            = $self->{algorithm} eq 'RS256' ? ('v1.5') : ();

    return {
        type     => 'public-key',
        id       => $response->{id},
        response => {
            clientDataJSON    => $client_data,
            authenticatorData => encode_base64url($authenticator_data),
            signature         => encode_base64url(
                $self->{key}->sign_message(
                    $authenticator_data . sha256( decode_base64url($client_data) ), 'SHA256', @padding
                )
            ),
            userHandle => $response->{user_handle},
        },
    };
}

=head3 register

=cut

sub register {
    my ( $self, $patron, $changes ) = @_;
    my $webauthn = Koha::Auth::WebAuthn->new;
    my $params   = { patron => $patron, session_id => 'registration', passwordless => 1, %{ $changes // {} } };

    return $webauthn->verify_registration(
        { %{$params}, response => $self->create( $webauthn->registration_options($params) ) } )->store;
}

=head2 Internal helpers

=head3 _public_key

Encode the test key in the COSE format used during registration.

=head3 _authenticator_data

Assemble the relying party hash, flags, signature counter and optional
credential data and extensions returned by the virtual authenticator.

=head3 _client_data

Encode the browser's client data for the requested operation and origin.

=cut

sub _public_key {
    my ($self) = @_;

    if ( $self->{algorithm} eq 'ES256' ) {
        my ( $x, $y ) = unpack 'x a32 a32', $self->{key}->export_key_raw('public');
        return "\xa5\x01\x02\x03\x26\x20\x01\x21\x58\x20$x\x22\x58\x20$y";
    }

    my $n = pack 'H*', $self->{key}->key2hash->{N};
    return "\xa4\x01\x03\x03\x39\x01\x00\x20\x59\x01\x00$n\x21\x43\x01\x00\x01";
}

sub _authenticator_data {
    my ( $response, $attested_credential ) = @_;

    my $extensions = $response->{extensions} ? encode_cbor( $response->{extensions} ) : q{};

    my $flags = $response->{flags};
    if ( !defined $flags ) {
        $flags = ( $attested_credential ? 0x40 : 0 ) | ( $extensions ? 0x80 : 0 );
        $flags |= $FLAGS{$_} foreach grep { $response->{$_} } keys %FLAGS;
    }

    return
          sha256( $response->{rp_id} )
        . pack( 'C N', $flags, $response->{sign_count} )
        . ( $attested_credential // q{} )
        . $extensions;
}

sub _client_data {
    my ( $type, $options, $response ) = @_;

    return encode_base64url(
        encode_json(
            {
                type        => $type,
                challenge   => $options->{challenge},
                origin      => $response->{origin},
                crossOrigin => JSON::false,
                %{ $response->{client_data} // {} },
            }
        )
    );
}

1;
