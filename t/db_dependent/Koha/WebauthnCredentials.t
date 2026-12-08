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

use Test::More tests => 3;

use Test::NoWarnings;

use t::lib::Mocks;
use t::lib::Mocks::Authenticator;
use t::lib::TestBuilder;

use Koha::Database;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'filter_by_usable() tests' => sub {

    plan tests => 4;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons' } );

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://old.example.org' );
    my $old_credential = t::lib::Mocks::Authenticator->new->register($patron);

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org' );
    my $credential = t::lib::Mocks::Authenticator->new->register($patron);
    t::lib::Mocks::Authenticator->new->register( $builder->build_object( { class => 'Koha::Patrons' } ) );

    my $usable = sub { [ $patron->webauthn_credentials->filter_by_usable->get_column('webauthn_credential_id') ] };

    is_deeply( $usable->(), [ $credential->id ], 'Only the credential for the current address' );

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org:8443' );
    is_deeply( $usable->(), [ $credential->id ], 'The port does not matter' );

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://old.example.org' );
    is_deeply( $usable->(), [ $old_credential->id ], 'Credentials work again if the address comes back' );

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', q{} );
    is_deeply( $usable->(), [], 'None without an address' );

    $schema->storage->txn_rollback;
};

subtest 'The patron is merged or deleted' => sub {

    plan tests => 3;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org' );

    my ( $patron, $duplicate, $former_patron ) =
        map { $builder->build_object( { class => 'Koha::Patrons', value => { flags => undef } } ) } 1 .. 3;
    my @credentials = map { t::lib::Mocks::Authenticator->new->register($_) } $duplicate, $former_patron;

    $patron->merge_with( [ $duplicate->id ] );
    is( $patron->webauthn_credentials->count, 0,     'A credential never opens the account of somebody else' );
    is( $credentials[0]->get_from_storage,    undef, 'It is deleted with the duplicate' );

    $former_patron->delete;
    is( $credentials[1]->get_from_storage, undef, 'It is deleted with the patron' );

    $schema->storage->txn_rollback;
};
