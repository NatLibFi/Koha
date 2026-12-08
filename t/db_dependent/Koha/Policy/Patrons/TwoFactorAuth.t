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

use Test::MockModule;
use Test::MockObject;
use Test::NoWarnings;
use Test::More tests => 11;

use Koha::Database;
use Koha::Policy::Patrons::TwoFactorAuth;

use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

# Which credentials work at the current address is tested in Koha/WebauthnCredentials.t
my $credentials = Test::MockModule->new('Koha::WebauthnCredentials');
$credentials->mock( 'filter_by_usable', sub { $_[0] } );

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

subtest 'is_recent_login' => sub {

    plan tests => 3;

    my $age     = 0;
    my $session = Test::MockObject->new->mock( ctime => sub { time - $age } );
    ok( Koha::Policy::Patrons::TwoFactorAuth->is_recent_login($session), 'The user has just logged in' );

    $age = Koha::Policy::Patrons::TwoFactorAuth::MAX_SESSION_AGE + 1;
    ok( !Koha::Policy::Patrons::TwoFactorAuth->is_recent_login($session), 'Too long ago' );

    ok( !Koha::Policy::Patrons::TwoFactorAuth->is_recent_login(undef), 'No session' );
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

subtest 'can_add' => sub {

    my @tests = (

        # requirement  auth_method   secret    used     otp security_key
        [ 'disabled', 'password',   undef,    undef,     0, 0 ],
        [ 'disabled', 'two-factor', undef,    'passkey', 0, 0 ],
        [ 'enabled',  'password',   undef,    undef,     1, 1 ],
        [ 'enforced', 'password',   undef,    undef,     1, 1 ],
        [ 'enabled',  'two-factor', undef,    undef,     0, 0 ],
        [ 'enabled',  'two-factor', undef,    'passkey', 1, 1 ],
        [ 'enabled',  'two-factor', 'secret', undef,     0, 0 ],
        [ 'enabled',  'two-factor', 'secret', 'otp',     0, 1 ],
    );

    plan tests => 2 * @tests;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 4 } } );

    foreach my $test (@tests) {
        my ( $requirement, $auth_method, $secret, $used_method, $otp, $security_key ) = @$test;

        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', $requirement );
        $patron->set( { auth_method => $auth_method, secret => $secret } );
        my $policy = $patron->two_factor_policy( { used_method => $used_method } );

        my $name = join ', ', $requirement, $auth_method, $secret // 'no code',
            'used: ' . ( $used_method // 'nothing' );
        is( $policy->can_add('otp'),          $otp,          "Code: $name" );
        is( $policy->can_add('security_key'), $security_key, "Key: $name" );
    }

    $schema->storage->txn_rollback;
};

subtest 'can_disable' => sub {

    plan tests => 3;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 4 } } );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
    ok( $patron->two_factor_policy->can_disable, 'It is up to the patron' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced' );
    ok( !$patron->two_factor_policy->can_disable, 'It is required' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'enforced' );
    ok( !$patron->set( { flags => 1 } )->store->two_factor_policy->can_disable, 'It is required for superlibrarians' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    $schema->storage->txn_rollback;
};

subtest 'can_remove' => sub {

    plan tests => 6;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { secret => undef } } );
    my ( $credential, $another_credential ) = map {
        $builder->build_object(
            {
                class => 'Koha::WebauthnCredentials',
                value => { borrowernumber => $patron->id, last_used_date => $_ }
            }
        )
    } '2026-12-09 08:00:00', undef;
    my $policy = $patron->two_factor_policy;

    ok( !$policy->can_remove($credential),        'The other one has never been used' );
    ok( $policy->can_remove($another_credential), 'One that has never been used' );

    $another_credential->last_used_date('2026-12-08 08:00:00')->store;
    ok( $policy->can_remove($credential), 'Both have been used' );

    $credentials->mock( 'filter_by_usable', sub { $_[0]->search( { webauthn_credential_id => $credential->id } ) } );
    ok( !$policy->can_remove($credential),        'Not the last one that can be used' );
    ok( $policy->can_remove($another_credential), 'One that cannot be used' );

    $patron->secret('a secret');
    ok( $policy->can_remove($credential), 'There is also a code' );
    $credentials->mock( 'filter_by_usable', sub { $_[0] } );

    $schema->storage->txn_rollback;
};

subtest 'can_remove_codes' => sub {

    plan tests => 5;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons', value => { secret => 'a secret' } } );
    my $policy = $patron->two_factor_policy;

    ok( !$policy->can_remove_codes, 'There is nothing else' );

    my $credential = $builder->build_object(
        {
            class => 'Koha::WebauthnCredentials',
            value => { borrowernumber => $patron->id, last_used_date => undef }
        }
    );
    ok( !$policy->can_remove_codes, 'There is a key, but it has never been used' );

    $credential->last_used_date('2026-12-09 08:00:00')->store;
    ok( $policy->can_remove_codes, 'There is also a key that has been used' );

    $credentials->mock( 'filter_by_usable', sub { $_[0]->search( { webauthn_credential_id => undef } ) } );
    ok( !$policy->can_remove_codes, 'The key cannot be used' );
    $credentials->mock( 'filter_by_usable', sub { $_[0] } );

    $patron->secret(undef);
    ok( !$policy->can_remove_codes, 'There are no codes' );

    $schema->storage->txn_rollback;
};

subtest 'auth_method has been changed, but the keys are still there' => sub {

    plan tests => 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    my $patron =
        $builder->build_object( { class => 'Koha::Patrons', value => { flags => 4, auth_method => 'password' } } );
    $builder->build_object( { class => 'Koha::WebauthnCredentials', value => { borrowernumber => $patron->id } } );

    my $policy = $patron->two_factor_policy;
    is( $policy->next_step,          'additional-auth-needed', 'The password is not enough to log in' );
    is( $policy->can_add('passkey'), 0,                        'The password is not enough to add another one' );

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
