package Koha::Exceptions::WebAuthn;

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

use Koha::Exception;

use Exception::Class (
    'Koha::Exceptions::WebAuthn' => {
        isa => 'Koha::Exception',
    },
    'Koha::Exceptions::WebAuthn::Unavailable' => {
        isa         => 'Koha::Exceptions::WebAuthn',
        description => 'Passkeys cannot be used',
        fields      => ['reason'],
    },
    'Koha::Exceptions::WebAuthn::NotAllowed' => {
        isa         => 'Koha::Exceptions::WebAuthn',
        description => 'The credential cannot be added to this account',
    },
    'Koha::Exceptions::WebAuthn::VerificationFailed' => {
        isa         => 'Koha::Exceptions::WebAuthn',
        description => 'The response of the authenticator is not valid',
    },
);

=head1 NAME

Koha::Exceptions::WebAuthn - Base class for WebAuthn exceptions

=head1 Exceptions

=head2 Koha::Exceptions::WebAuthn

Generic WebAuthn exception

=head2 Koha::Exceptions::WebAuthn::Unavailable

Passkeys cannot be used on this server. The I<reason> is explained in L<Koha::Auth::WebAuthn>.

=head2 Koha::Exceptions::WebAuthn::NotAllowed

The credential cannot be added to this account, see I<can_add> in L<Koha::Policy::Patrons::TwoFactorAuth>.

=head2 Koha::Exceptions::WebAuthn::VerificationFailed

The response of the authenticator is not valid. The message tells why, it is meant for the log.

=cut

1;
