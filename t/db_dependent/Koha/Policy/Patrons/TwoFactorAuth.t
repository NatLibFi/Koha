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
use Test::More tests => 13;

use Koha::Database;
use Koha::Policy::Patrons::TwoFactorAuth;

use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

# Which credentials work at the current address is tested in Koha/WebauthnCredentials.t
my $credentials = Test::MockModule->new('Koha::WebauthnCredentials');
$credentials->mock( 'filter_by_usable', sub { $_[0] } );

# Creates a staff member who owns these methods
sub build_staff_member {
    my %owned = map { $_ => 1 } @_;

    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => {
                flags       => 4,
                auth_method => %owned      ? 'two-factor' : 'password',
                secret      => $owned{otp} ? 'a secret'   : undef,
            }
        }
    );

    my %transports = ( passkey => 'internal', security_key => 'usb' );
    foreach my $method ( grep { $owned{$_} } keys %transports ) {
        $builder->build_object(
            {
                class => 'Koha::WebauthnCredentials',
                value => {
                    borrowernumber  => $patron->id,
                    transports      => $transports{$method},
                    backup_eligible => 0,
                }
            }
        );
    }

    return $patron;
}

subtest 'is_enabled' => sub {

    plan tests => 6;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'disabled' );
    ok( !Koha::Policy::Patrons::TwoFactorAuth->is_enabled, 'Nobody needs a second factor' );

    for my $value (qw( enabled enforced enforced_passkey enforced_security_key )) {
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

subtest 'requirement, next_step and the accepted methods' => sub {

    my $ASK    = 'additional-auth-needed';
    my $SET_UP = 'setup-additional-auth-needed';

    my @logins = (

        # requirement, what the patron owns, what was used in this login, next step, what can be used for it
        [ 'disabled',              q{},                    q{},            'completed' ],
        [ 'disabled',              'otp security_key',     q{},            'completed' ],
        [ 'enabled',               q{},                    q{},            'completed' ],
        [ 'enabled',               'otp',                  q{},            $ASK, 'otp' ],
        [ 'enabled',               'otp passkey',          q{},            $ASK, 'otp passkey' ],
        [ 'enabled',               'otp passkey',          'otp',          'completed' ],
        [ 'enforced',              q{},                    q{},            $SET_UP ],
        [ 'enforced',              'otp',                  q{},            $ASK, 'otp' ],
        [ 'enforced',              'otp',                  'otp',          'completed' ],
        [ 'enforced',              'security_key passkey', q{},            $ASK, 'passkey security_key' ],
        [ 'enforced_passkey',      q{},                    q{},            $SET_UP ],
        [ 'enforced_passkey',      'otp',                  q{},            $ASK, 'otp' ],
        [ 'enforced_passkey',      'otp',                  'otp',          $SET_UP ],
        [ 'enforced_passkey',      'otp passkey',          q{},            $ASK, 'passkey' ],
        [ 'enforced_passkey',      'otp passkey',          'otp',          $ASK, 'passkey' ],
        [ 'enforced_passkey',      'passkey',              'passkey',      'completed' ],
        [ 'enforced_passkey',      'security_key passkey', q{},            $ASK, 'passkey security_key' ],
        [ 'enforced_passkey',      'security_key',         'security_key', 'completed' ],
        [ 'enforced_security_key', q{},                    q{},            $SET_UP ],
        [ 'enforced_security_key', 'otp',                  q{},            $ASK, 'otp' ],
        [ 'enforced_security_key', 'otp',                  'otp',          $SET_UP ],
        [ 'enforced_security_key', 'otp passkey',          q{},            $ASK, 'passkey' ],
        [ 'enforced_security_key', 'otp passkey',          'passkey',      $SET_UP ],
        [ 'enforced_security_key', 'security_key passkey', q{},            $ASK, 'security_key' ],
        [ 'enforced_security_key', 'security_key passkey', 'passkey',      $ASK, 'security_key' ],
        [ 'enforced_security_key', 'security_key',         'security_key', 'completed' ],
    );

    plan tests => 2 * @logins + 1;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    foreach my $login (@logins) {
        my ( $requirement, $owned, $used_method, $next_step, $accepted ) = @$login;

        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', $requirement );
        my $patron = build_staff_member( split / /, $owned );
        my $policy = $patron->two_factor_policy( { used_method => $used_method || undef } );

        my $name = sprintf '%s, owned: %s, used: %s', $requirement, $owned || 'nothing', $used_method || 'nothing';
        is( $policy->next_step, $next_step, "$name: $next_step" );

        if ( $next_step eq $ASK ) {
            my @accepted = map { $_->method } $policy->accepted_credentials->as_list;
            push @accepted, 'otp' if $policy->accepts_code;
            is( join( q{ }, sort @accepted ), $accepted, "Accepted: $accepted" );
        } else {
            is( $policy->requirement, $requirement, "Requirement: $requirement" );
        }
    }

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );
    is( build_staff_member()->two_factor_policy->is_met_by('something else'), 0, 'An unknown method is never enough' );

    $schema->storage->txn_rollback;
};

subtest 'can_add' => sub {

    my @tests = (

        # requirement, what the patron owns, what was used in this login, what can be added
        [ 'disabled',              q{},            q{},            q{} ],
        [ 'disabled',              'passkey',      'passkey',      q{} ],
        [ 'enabled',               q{},            q{},            'security_key otp passkey' ],
        [ 'enabled',               'passkey',      q{},            q{} ],
        [ 'enabled',               'passkey',      'passkey',      'security_key otp passkey' ],
        [ 'enabled',               'otp',          q{},            q{} ],
        [ 'enabled',               'otp',          'otp',          'security_key passkey' ],
        [ 'enforced',              q{},            q{},            'security_key otp passkey' ],
        [ 'enforced_passkey',      q{},            q{},            'security_key passkey' ],
        [ 'enforced_passkey',      'otp',          q{},            q{} ],
        [ 'enforced_passkey',      'otp',          'otp',          'security_key passkey' ],
        [ 'enforced_security_key', q{},            q{},            'security_key' ],
        [ 'enforced_security_key', 'passkey',      q{},            q{} ],
        [ 'enforced_security_key', 'passkey',      'passkey',      'security_key' ],
        [ 'enforced_security_key', 'security_key', 'security_key', 'security_key' ],
    );

    plan tests => scalar @tests;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    foreach my $test (@tests) {
        my ( $requirement, $owned, $used_method, $can_add ) = @$test;

        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', $requirement );
        my $patron = build_staff_member( split / /, $owned );
        my $policy = $patron->two_factor_policy( { used_method => $used_method || undef } );

        is(
            join( q{ }, grep { $policy->can_add($_) } qw( security_key otp passkey ) ), $can_add,
            sprintf '%s, owned: %s, used: %s', $requirement, $owned || 'nothing', $used_method || 'nothing'
        );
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

subtest 'What the next login accepts after removing a method' => sub {
    plan tests => 7;

    $schema->storage->txn_begin;
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_passkey' );

    my $patron = build_staff_member( 'otp', 'security_key' );
    my $policy = $patron->two_factor_policy( { used_method => 'security_key' } );
    my $used   = $patron->webauthn_credentials->next;
    $used->last_used_date('2026-12-09 08:00:00')->store;
    ok( $policy->can_remove($used), 'With no keys left the code leads to setup' );

    my $new = $builder->build_object(
        {
            class => 'Koha::WebauthnCredentials',
            value => {
                borrowernumber => $patron->id, transports => 'usb', backup_eligible => 0, last_used_date => undef,
            }
        }
    );
    ok( !$policy->can_remove($used), 'The next login would ask for the new key, not the code' );
    ok( $policy->can_remove($new),   'The working key would remain' );

    my $passkey = $builder->build_object(
        {
            class => 'Koha::WebauthnCredentials',
            value => {
                borrowernumber => $patron->id, transports => 'internal', last_used_date => '2026-12-09 09:00:00',
            }
        }
    );
    ok( $policy->can_remove($used), 'The passkey is accepted and has been used' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' );
    $patron->secret(undef)->store;
    ok( !$policy->can_remove($used), 'The passkey no longer meets the requirement' );

    $used->delete;
    $patron->secret('fixture')->store;
    ok( !$policy->can_remove_codes, 'Only the untried security key would be offered' );
    $new->last_used_date('2026-12-09 10:00:00')->store;
    ok( $policy->can_remove_codes, 'The security key has now been used' );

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

    plan tests => 19;

    $schema->storage->txn_begin;

    my $librarian      = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 4 } } );
    my $superlibrarian = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 1 } } );

    my @settings = (

        # for staff   for superlibrarians   what applies to them
        [ 'disabled',              'inherit',               'disabled' ],
        [ 'disabled',              'enforced',              'enforced' ],
        [ 'enabled',               'inherit',               'enabled' ],
        [ 'enabled',               'enforced',              'enforced' ],
        [ 'enforced',              'inherit',               'enforced' ],
        [ 'enforced',              'enforced',              'enforced' ],
        [ 'enabled',               'enforced_security_key', 'enforced_security_key' ],
        [ 'enforced_passkey',      'enforced',              'enforced_passkey' ],
        [ 'enforced_security_key', 'enforced_passkey',      'enforced_security_key' ],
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

subtest 'is_passkey_login_available' => sub {

    my $unavailable_reason;
    my $webauthn = Test::MockModule->new('Koha::Auth::WebAuthn');
    $webauthn->mock( 'unavailable_reason', sub { $unavailable_reason } );

    my @tests = (

        # TwoFactorAuthenticationPasswordless, TwoFactorAuthentication, for superlibrarians, reason, is available
        [ 1, 'enabled',  'inherit',  undef,      1 ],
        [ 1, 'disabled', 'enforced', undef,      1 ],
        [ 0, 'enabled',  'inherit',  undef,      0 ],
        [ 1, 'disabled', 'inherit',  undef,      0 ],
        [ 1, 'enabled',  'inherit',  'base_url', 0 ],
    );

    plan tests => scalar @tests;

    foreach my $test (@tests) {
        my ( $is_allowed, $staff, $superlibrarians, $reason, $is_available ) = @$test;

        t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless',     $is_allowed );
        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 $staff );
        t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', $superlibrarians );
        $unavailable_reason = $reason;

        is(
            Koha::Policy::Patrons::TwoFactorAuth->is_passkey_login_available, $is_available,
            join q{, }, $is_allowed, $staff, $superlibrarians, $reason // 'available'
        );
    }
};

subtest 'can_replace_password' => sub {

    my $webauthn = Test::MockModule->new('Koha::Auth::WebAuthn');
    $webauthn->mock( 'unavailable_reason', sub { undef } );

    my @tests = (

        # requirement, what can be used without a password
        [ 'disabled',              q{} ],
        [ 'enabled',               'security_key passkey' ],
        [ 'enforced',              'security_key passkey' ],
        [ 'enforced_passkey',      'security_key passkey' ],
        [ 'enforced_security_key', 'security_key' ],
    );

    plan tests => @tests + 2;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless',     1 );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );

    my $policy         = build_staff_member()->two_factor_policy;
    my $usable_methods = sub {
        join q{ }, grep { $policy->can_replace_password($_) } qw( security_key otp passkey );
    };

    foreach my $test (@tests) {
        my ( $requirement, $methods ) = @$test;
        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', $requirement );
        is( $usable_methods->(), $methods, $requirement );
    }

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'disabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'enforced' );
    is( $usable_methods->(), q{}, 'Only superlibrarians use two-factor authentication' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',             'enabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 0 );
    is( $usable_methods->(), q{}, 'The password is always needed' );

    $schema->storage->txn_rollback;
};
