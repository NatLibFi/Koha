#!/usr/bin/perl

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

use Test::NoWarnings;
use Test::More tests => 3;

use Koha::Database;
use Koha::WebauthnChallenges;

my $schema = Koha::Database->new->schema;

subtest 'issue() tests' => sub {

    plan tests => 4;

    $schema->storage->txn_begin;

    my $challenge = Koha::WebauthnChallenges->issue('session');
    like( $challenge, qr/\A[A-Za-z0-9_-]{43}\z/, '32 bytes, base64url encoded' );
    isnt( Koha::WebauthnChallenges->issue('session'), $challenge, 'The next one is different' );

    Koha::WebauthnChallenges->find($challenge)->expires( time - 1 )->store;
    Koha::WebauthnChallenges->issue('session');
    is( Koha::WebauthnChallenges->find($challenge), undef,                         'Expired challenges are removed' );
    is( Koha::WebauthnChallenges->search( { session_id => 'session' } )->count, 2, 'The others are kept' );

    $schema->storage->txn_rollback;
};

subtest 'redeem() tests' => sub {

    plan tests => 8;

    $schema->storage->txn_begin;

    my $challenge = Koha::WebauthnChallenges->issue('session');

    ok( !Koha::WebauthnChallenges->redeem( $challenge,                       'another' ), 'Not for another session' );
    ok( !Koha::WebauthnChallenges->redeem( $challenge =~ tr/a-zA-Z/A-Za-z/r, 'session' ), 'Case matters' );
    ok( !Koha::WebauthnChallenges->redeem( { '!=' => 'anything' },           'session' ), 'Not a search condition' );
    ok( !Koha::WebauthnChallenges->redeem( q{},                              'session' ), 'Not without a challenge' );

    ok( Koha::WebauthnChallenges->redeem( $challenge,  'session' ), 'The session that has asked for it can use it' );
    ok( !Koha::WebauthnChallenges->redeem( $challenge, 'session' ), 'But only once' );

    $challenge = Koha::WebauthnChallenges->issue('session');
    Koha::WebauthnChallenges->find($challenge)->expires(time)->store;
    ok( !Koha::WebauthnChallenges->redeem( $challenge, 'session' ), 'Not when it has expired' );

    my $lifetime = Koha::WebauthnChallenges->find( Koha::WebauthnChallenges->issue('session') )->expires - time;
    ok( $lifetime > 590 && $lifetime <= 600, 'Ten minutes are enough for everybody' );

    $schema->storage->txn_rollback;
};
