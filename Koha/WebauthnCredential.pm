package Koha::WebauthnCredential;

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

use List::Util   qw( all );
use MIME::Base64 qw( encode_base64url );

use base qw(Koha::Object);

=head1 NAME

Koha::WebauthnCredential - Passkey or security key of a patron

=head1 API

=head2 Instance methods

=head3 descriptor

    my $descriptor = $credential->descriptor;

Returns the credential as browsers expect it in I<allowCredentials> and I<excludeCredentials>.

=cut

sub descriptor {
    my ($self) = @_;

    return {
        type       => 'public-key',
        id         => encode_base64url( $self->credential_id ),
        transports => [ $self->_transports ],
    };
}

=head3 method

    my $method = $credential->method;

Returns I<security_key> for a security key: it connects to the computer from outside and
cannot be copied. Everything else is a I<passkey>, also if too little is known.

This is what the authenticator and the browser tell. Koha does not ask for an attestation,
so it does not know the model of a key.

=cut

sub method {
    my ($self) = @_;

    my @transports  = $self->_transports;
    my $is_external = @transports && all { /\A(?:ble|nfc|smart-card|usb)\z/ } @transports;

    return $is_external && !$self->backup_eligible ? 'security_key' : 'passkey';
}

=head3 log_info

    my $info = $credential->log_info;

Returns the Koha row number and the name for the staff action log.

=cut

sub log_info {
    my ($self) = @_;

    return { webauthn_credential_id => $self->id, nickname => $self->nickname };
}

=head2 Internal methods

=head3 _transports

=cut

sub _transports {
    my ($self) = @_;

    return split /,/, $self->transports // q{};
}

=head3 _type

=cut

sub _type {
    return 'WebauthnCredential';
}

1;
