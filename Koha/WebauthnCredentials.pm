package Koha::WebauthnCredentials;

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

use Try::Tiny qw( try );

use Koha::Auth::WebAuthn;
use Koha::WebauthnCredential;

use base qw(Koha::Objects);

=head1 NAME

Koha::WebauthnCredentials - Passkeys and security keys of patrons

=head1 API

=head2 Instance methods

=head3 filter_by_usable

    my $credentials = $patron->webauthn_credentials->filter_by_usable;

Returns the credentials that work at the current address of the staff interface. There are none
if L<Koha::Auth::WebAuthn> is not available.

=cut

sub filter_by_usable {
    my ($self) = @_;

    my $webauthn = try { Koha::Auth::WebAuthn->new } or return $self->empty;

    return $self->search( { rp_id => $webauthn->rp_id } );
}

=head2 Internal methods

=head3 _type

=cut

sub _type {
    return 'WebauthnCredential';
}

=head3 object_class

=cut

sub object_class {
    return 'Koha::WebauthnCredential';
}

1;
