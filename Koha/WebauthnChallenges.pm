package Koha::WebauthnChallenges;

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

use Bytes::Random::Secure;
use MIME::Base64 qw( encode_base64url );

use Koha::WebauthnChallenge;

use base qw(Koha::Objects);

use constant LIFETIME => 600;    # seconds

=head1 NAME

Koha::WebauthnChallenges - Random values that authenticators have to sign

=head1 SYNOPSIS

    my $challenge = Koha::WebauthnChallenges->issue($session_id);

    # Later, with the response of the authenticator
    my $is_valid = Koha::WebauthnChallenges->redeem( $challenge, $session_id );

=head1 API

=head2 Class methods

=head3 issue

    my $challenge = Koha::WebauthnChallenges->issue($session_id);

Returns a new challenge for this session, it is valid for ten minutes.

=cut

sub issue {
    my ( $class, $session_id ) = @_;

    $class->search( { expires => { '<=' => time } } )->delete;

    return Koha::WebauthnChallenge->new(
        {
            challenge  => encode_base64url( Bytes::Random::Secure->new( NonBlocking => 1 )->bytes(32) ),
            session_id => $session_id,
            expires    => time + LIFETIME,
        }
    )->store->challenge;
}

=head3 redeem

    my $is_valid = Koha::WebauthnChallenges->redeem( $challenge, $session_id );

Returns true if the challenge was issued for this session and has not expired. It does so
only once, even for requests at the same time: only one of them can delete the row.

=cut

sub redeem {
    my ( $class, $challenge, $session_id ) = @_;

    return $class->search(
        {
            challenge  => "$challenge",      # comes from the browser and must not become a search condition
            session_id => $session_id,
            expires    => { '>' => time },
        }
    )->delete == 1;
}

=head2 Internal methods

=head3 _type

=cut

sub _type {
    return 'WebauthnChallenge';
}

=head3 object_class

=cut

sub object_class {
    return 'Koha::WebauthnChallenge';
}

1;
