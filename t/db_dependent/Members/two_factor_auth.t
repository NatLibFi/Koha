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
use utf8;

use FindBin;
use JSON qw( from_json );
use Test::MockModule;
use Test::MockObject;
use Test::More tests => 2;
use Test::NoWarnings;

use Koha::ActionLogs;
use Koha::Database;
use Koha::Policy::Patrons::TwoFactorAuth;

use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'Manage keys and codes in the staff account' => sub {
    plan tests => 23;

    $schema->storage->txn_begin;
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );
    t::lib::Mocks::mock_preference( 'BorrowersLog',            1 );
    t::lib::Mocks::mock_preference( 'staffClientBaseURL',      'https://staff.example.org' );

    my ( $owner, $other ) =
        map {
        $builder->build_object(
            { class => 'Koha::Patrons', value => { flags => 4, secret => undef, auth_method => 'two-factor' } } )
        } 1 .. 2;
    my ( $key, $another ) = map {
        $builder->build_object(
            {
                class => 'Koha::WebauthnCredentials',
                value => {
                    borrowernumber => $_->id, nickname => 'Blue', rp_id => 'staff.example.org', last_used_date => undef
                }
            }
        )
    } $owner, $other;
    t::lib::Mocks::mock_userenv( { patron => $owner } );

    my $session = Test::MockObject->new;
    my $created = time;
    $session->mock( ctime => sub { $created } );
    $session->mock( param => sub { undef } );
    my $template = Test::MockObject->new;
    my %vars;
    $template->mock( param  => sub { shift; %vars = ( %vars, @_ ) } );
    $template->mock( output => sub { q{} } );

    my $auth = Test::MockModule->new('C4::Auth');
    $auth->redefine( get_template_and_user => sub { return ( $template, $owner->id, undef ) } );
    $auth->redefine( get_session           => sub { $session } );
    my $output = Test::MockModule->new('C4::Output');
    $output->redefine( output_html_with_http_headers => sub { 1 } );

    my $cgi    = Test::MockModule->new('CGI');
    my $new    = CGI->can('new');
    my $submit = sub {
        my ($params) = @_;
        %vars = ();
        $cgi->redefine( new => sub { $new->( 'CGI', $params ) } );
        do "$FindBin::Bin/../../../members/two_factor_auth.pl" or die $@ || $!;
        return $vars{key_result};
    };
    my $rename = sub {
        my ( $credential, $nickname ) = @_;
        $submit->( { op => 'cud-rename-key', webauthn_credential_id => $credential->id, nickname => $nickname } );
        return $credential->get_from_storage->nickname;
    };
    my $log = Koha::ActionLogs->search( { module => 'MEMBERS', action => 'RENAME 2FA KEY', object => $owner->id } );
    is( $rename->( $another, 'Red' ),     'Blue', 'Another account keeps its own key name' );
    is( $rename->( $key,     'x' x 256 ), 'Blue', 'A name longer than the column is not stored' );

    $created = time - Koha::Policy::Patrons::TwoFactorAuth::MAX_SESSION_AGE() - 1;
    is( $rename->( $key, 'Red' ), 'Blue',           'An old login can only view the names' );
    is( $vars{key_result},        'login_required', 'The owner knows the new name was not saved' );
    my $remove = { op => 'cud-remove-key', webauthn_credential_id => $key->id };
    is( $submit->($remove), 'login_required', 'Repeat login before removing a key' );
    ok( $key->get_from_storage, 'The key is still there' );
    is( $log->count, 0, 'No changes were logged' );

    $created = time;
    my $name = 'Синій — Ä';
    is( $rename->( $key, " $name " ), $name, 'The owner can change the name' );
    is( $log->count,                  1,     'One change was logged' );
    is_deeply(
        from_json( $log->next->info ),
        { webauthn_credential_id => $key->id, previous_nickname => 'Blue', nickname => $name },
        'The log relates both names to the same key'
    );

    is( $submit->($remove), 'cannot_remove', 'This is the only key' );
    my $backup = $builder->build_object(
        {
            class => 'Koha::WebauthnCredentials',
            value =>
                { borrowernumber => $owner->id, rp_id => 'old.example.org', last_used_date => '2025-01-01 12:00:00' }
        }
    );
    is( $submit->($remove), 'cannot_remove', 'An old address does not count' );
    is_deeply( $vars{usable_keys}, { $key->id => 1 }, 'Only the current key is marked as usable' );
    $backup->rp_id('staff.example.org')->store;
    is( $submit->($remove), 'removed', 'A second key has been used' );
    ok( !$key->get_from_storage,   'The selected key is gone' );
    ok( $backup->get_from_storage, 'The other key remains' );
    my $entry =
        Koha::ActionLogs->search( { module => 'MEMBERS', action => 'REMOVE 2FA KEY', object => $owner->id } )->next;
    is_deeply(
        from_json( $entry->info ), { webauthn_credential_id => $key->id, nickname => $name },
        'Logged the removed key'
    );
    is( $submit->($remove), 'missing', 'The key was already removed' );

    my $codes = { op => 'cud-remove-codes' };
    $owner->secret('fixture')->store;
    $backup->last_used_date(undef)->store;
    is( $submit->($codes), 'cannot_remove_codes', 'The key has not been used yet' );
    ok( $owner->get_from_storage->secret, 'Codes are still enabled' );
    $backup->last_used_date('2025-01-01 12:00:00')->store;
    is( $submit->($codes),                'codes_removed', 'The owner can stop using codes' );
    is( $owner->get_from_storage->secret, undef,           'Codes have been removed' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced' );
    $submit->( { op => 'cud-disable-2FA' } );
    ok( $backup->get_from_storage, 'Two-factor authentication is required' );
    $schema->storage->txn_rollback;
};
