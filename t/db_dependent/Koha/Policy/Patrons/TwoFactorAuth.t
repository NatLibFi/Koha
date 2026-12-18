#!/usr/bin/perl

# Copyright 2026 Koha Development Team
#
# This file is part of Koha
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
use Test::More tests => 5;

use Koha::Database;
use Koha::Policy::Patrons::TwoFactorAuth;

use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'is_enabled' => sub {

    plan tests => 4;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'disabled' );
    ok( !Koha::Policy::Patrons::TwoFactorAuth->is_enabled, 'Nobody needs a second factor' );

    for my $value (qw( enabled enforced )) {
        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', $value );
        ok( Koha::Policy::Patrons::TwoFactorAuth->is_enabled, "A second factor can be needed when $value" );
    }

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'enforced' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'disabled' );
    ok( Koha::Policy::Patrons::TwoFactorAuth->is_enabled, 'Superlibrarians need a second factor' );
};

subtest 'requirement and next_step' => sub {

    plan tests => 9;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 4 } } );

    my @logins = (

        # requirement  auth_method     next step once the password has been checked
        [ 'disabled', 'password',   'completed' ],
        [ 'disabled', 'two-factor', 'completed' ],
        [ 'enabled',  'password',   'completed' ],
        [ 'enabled',  'two-factor', 'additional-auth-needed' ],
        [ 'enforced', 'password',   'setup-additional-auth-needed' ],
        [ 'enforced', 'two-factor', 'additional-auth-needed' ],
    );

    for my $login (@logins) {
        my ( $requirement, $auth_method, $next_step ) = @$login;

        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', $requirement );
        $patron->auth_method($auth_method);

        my $policy = $patron->two_factor_policy;
        is( $policy->requirement, $requirement, "Required: $requirement" ) if $auth_method eq 'password';
        is( $policy->next_step,   $next_step,   "$requirement, $auth_method" );
    }

    $schema->storage->txn_rollback;
};

subtest 'accepts_code' => sub {

    plan tests => 2;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { secret => undef } } );
    ok( !$patron->two_factor_policy->accepts_code, 'The patron does not have an app' );

    $patron->secret('a secret');
    ok( $patron->two_factor_policy->accepts_code, 'The patron has an app' );

    $schema->storage->txn_rollback;
};

subtest 'requirement for superlibrarians' => sub {

    plan tests => 13;

    $schema->storage->txn_begin;

    my $librarian      = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 4 } } );
    my $superlibrarian = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 1 } } );

    my @settings = (

        # for staff   for superlibrarians   what applies to them
        [ 'disabled', 'inherit',  'disabled' ],
        [ 'disabled', 'enforced', 'enforced' ],
        [ 'enabled',  'inherit',  'enabled' ],
        [ 'enabled',  'enforced', 'enforced' ],
        [ 'enforced', 'inherit',  'enforced' ],
        [ 'enforced', 'enforced', 'enforced' ],
    );

    for my $setting (@settings) {
        my ( $staff, $superlibrarians, $requirement ) = @$setting;

        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 $staff );
        t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', $superlibrarians );

        is( $librarian->two_factor_policy->requirement, $staff, "$staff, $superlibrarians: a staff member" );
        is(
            $superlibrarian->two_factor_policy->requirement, $requirement,
            "$staff, $superlibrarians: a superlibrarian"
        );
    }

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'something else' );
    is( $librarian->two_factor_policy->requirement, 'enabled', 'An unknown value does not disable it' );

    $schema->storage->txn_rollback;
};
