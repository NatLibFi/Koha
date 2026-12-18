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

use Mojo::JSON;
use Test::Exception;
use Test::MockModule;
use Test::Mojo;
use Test::More tests => 12;

use Test::NoWarnings;

use t::lib::Mocks;
use t::lib::Mocks::Authenticator;
use t::lib::Mocks::Logger;
use t::lib::TestBuilder;

use C4::Auth;
use Koha::ActionLogs;
use Koha::Database;
use Koha::Policy::Patrons::TwoFactorAuth;
use Koha::Notice::Messages;
use Koha::REST::V1::Auth::WebAuthn;
use Koha::WebauthnChallenges;
use Koha::WebauthnCredentials;

my $http_staff = t::lib::Mocks::Authenticator->http_origin('staff.example.org');
my $schema     = Koha::Database->new->schema;
my $builder    = t::lib::TestBuilder->new;

t::lib::Mocks::mock_preference( 'BorrowersLog',                            1 );
t::lib::Mocks::mock_preference( 'RESTBasicAuth',                           1 );
t::lib::Mocks::mock_preference( 'SessionStorage',                          'tmp' );       # mysql ends the transaction
t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
t::lib::Mocks::mock_preference( 'staffClientBaseURL',                      'https://staff.example.org' );

my $t      = Test::Mojo->new('Koha::REST::V1');
my $logger = t::lib::Mocks::Logger->new;          # after Mojolicious has got its own logger

my $OPTIONS      = '/api/v1/auth/webauthn/registration';
my $VERIFICATION = '/api/v1/auth/webauthn/registration/verification';
my $LOGIN        = '/api/v1/auth/webauthn/authentication';

sub build_staff_member {
    my ($values) = @_;
    return $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 4, auth_method => 'password', secret => undef, email => 'ada@example.org', %$values }
        }
    );
}

# Returns the session of a patron who has entered the password
sub log_in {
    my ( $patron, $params ) = @_;
    my $session = C4::Auth::get_session(q{});
    $session->param( 'number',   $patron->id );
    $session->param( 'id',       $patron->userid );
    $session->param( 'ip',       '127.0.0.1' );
    $session->param( 'lasttime', time );
    $session->param( $_,         $params->{$_} ) foreach keys %{$params};
    $session->flush;
    return $session->id;
}

sub post {
    my ( $session_id, $url, $json ) = @_;
    my $tx = $t->ua->build_tx( POST => $url => json => $json // {} );
    $tx->req->cookies( { name => 'CGISESSID', value => $session_id } ) if $session_id;
    $tx->req->env( { REMOTE_ADDR => '127.0.0.1' } );
    return $t->request_ok($tx);
}

# Adds a key like a browser does
sub add_key {
    my ( $session_id, $authenticator, $more ) = @_;
    my $options = post( $session_id, $OPTIONS )->status_is(200)->tx->res->json;
    return post( $session_id, $VERIFICATION, { credential => $authenticator->create($options), %{ $more // {} } } );
}

subtest 'First key of a patron' => sub {

    plan tests => 18;

    $schema->storage->txn_begin;

    my $patron     = build_staff_member( {} );
    my $session_id = log_in($patron);
    add_key( $session_id, t::lib::Mocks::Authenticator->new, { nickname => 'Blue key' } )->status_is(204);

    my @credentials = $patron->webauthn_credentials->as_list;
    is( scalar @credentials,                    1,            'The patron has a key' );
    is( $credentials[0]->nickname,              'Blue key',   'It has a name' );
    is( $patron->get_from_storage->auth_method, 'two-factor', 'It will be needed for the next login' );
    is(
        Koha::Notice::Messages->search( { borrowernumber => $patron->id, letter_code => '2FA_ADD_KEY' } )->count,
        1, 'The patron is informed'
    );
    is(
        Koha::ActionLogs->search( { module => 'MEMBERS', action => 'ADD 2FA KEY', object => $patron->id } )->count,
        1, 'It is in the action logs'
    );
    is( C4::Auth::get_session($session_id)->param('2FA-method'), undef, 'The key has not been used yet' );

    post( $session_id, $OPTIONS )->status_is(401);
    is( $patron->webauthn_credentials->count, 1, 'The password is not enough to add another one' );

    $patron = build_staff_member( { email => undef, emailpro => undef, B_email => undef } );
    add_key( log_in($patron), t::lib::Mocks::Authenticator->new )->status_is(204);
    is(
        Koha::Notice::Messages->search( { borrowernumber => $patron->id } )->count,
        0, 'There is no message without an address'
    );

    $schema->storage->txn_rollback;
};

subtest 'Adding a key when the notice cannot be queued' => sub {
    plan tests => 6;

    $schema->storage->txn_begin;

    my $patron = build_staff_member( {} );
    my $mock   = Test::MockModule->new('Koha::Patron');
    $mock->redefine( queue_notice => sub { die "Notice queue unavailable\n" } );
    $logger->clear;
    add_key( log_in($patron), t::lib::Mocks::Authenticator->new )->status_is(204);
    is( $patron->webauthn_credentials->count, 1, 'The key was saved once' );
    $logger->warn_like( qr/2FA_ADD_KEY.*Notice queue unavailable/, 'The log tells why the notice failed' );

    $schema->storage->txn_rollback;
};

subtest 'The login is not complete' => sub {

    plan tests => 16;

    $schema->storage->txn_begin;

    my $patron = build_staff_member( {} );

    foreach my $url ( $OPTIONS, $VERIFICATION ) {
        post( undef,                                  $url )->status_is(401);
        post( log_in( $patron, { number => undef } ), $url )->status_is(401);
    }

    $patron->auth_method('two-factor')->store;
    post( log_in( $patron, { 'waiting-for-2FA' => 1 } ), $OPTIONS )->status_is(401);
    $patron->auth_method('password')->store;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced' );
    my $session_id = log_in( $patron, { 'waiting-for-2FA-setup' => 1 } );
    add_key( $session_id, t::lib::Mocks::Authenticator->new )->status_is(204);
    is(
        C4::Auth::get_session($session_id)->param('waiting-for-2FA-setup'),
        1, 'The key has to be used to complete the login'
    );
    is( $patron->webauthn_credentials->count, 1, 'A key can be added if it is required to log in' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    $schema->storage->txn_rollback;
};

subtest 'A key is added for the logged in user only' => sub {

    plan tests => 12;

    $schema->storage->txn_begin;

    my $patron         = build_staff_member( {} );
    my $superlibrarian = build_staff_member( { flags => 1 } );
    my $session_id     = log_in($patron);

    foreach my $field (qw( patron_id borrowernumber )) {
        add_key( $session_id, t::lib::Mocks::Authenticator->new, { $field => $superlibrarian->id } )->status_is(400);
    }
    post( $session_id, "$OPTIONS?patron_id=" . $superlibrarian->id )->status_is(400);

    is( $superlibrarian->webauthn_credentials->count, 0, 'The superlibrarian does not have a key' );
    is( $patron->webauthn_credentials->count,         0, 'Nothing is added for a request with another patron' );

    $schema->storage->txn_rollback;
};

subtest 'Another key' => sub {

    plan tests => 18;

    $schema->storage->txn_begin;

    my $patron = build_staff_member( { auth_method => 'two-factor' } );
    t::lib::Mocks::Authenticator->new->register($patron);

    foreach my $url ( $OPTIONS, "$OPTIONS/", $VERIFICATION, "$VERIFICATION/" ) {
        post( log_in($patron), $url )->status_is(401);
    }

    my $session_id    = log_in( $patron, { '2FA-method' => 'security_key' } );
    my $authenticator = t::lib::Mocks::Authenticator->new;
    add_key( $session_id, $authenticator )->status_is(204);
    is( $patron->webauthn_credentials->count, 2, 'One of the keys was used to log in' );

    $logger->clear;
    add_key( $session_id, $authenticator )->status_is(409);

    my $credential = Koha::WebauthnCredential->new( { borrowernumber => $patron->id, transports => 'usb' } );
    throws_ok { Koha::REST::V1::Auth::WebAuthn::_add_credential( $credential, undef ) }
    'Koha::Exceptions::WebAuthn::NotAllowed',
        'Another login has added the first key in the meantime';

    $schema->storage->txn_rollback;
};

subtest 'A hardware key is required' => sub {

    plan tests => 12;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' );

    my $patron     = build_staff_member( {} );
    my $session_id = log_in( $patron, { 'waiting-for-2FA-setup' => 1 } );
    post( $session_id, $OPTIONS )->json_is( '/hints' => ['security-key'], 'The browser suggests one' );
    $logger->clear;
    add_key( $session_id, t::lib::Mocks::Authenticator->new( { transports => ['internal'] } ) )
        ->status_is(403)
        ->json_is( '/error_code' => 'not_allowed' );
    $logger->warn_like( qr/Key not added: .*NotAllowed/, 'The log tells the reason' );
    add_key( $session_id, t::lib::Mocks::Authenticator->new )->status_is(204);

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    $schema->storage->txn_rollback;
};

subtest 'The login must be recent' => sub {

    plan tests => 8;

    $schema->storage->txn_begin;

    my $patron = build_staff_member( {} );
    my $age    = Koha::Policy::Patrons::TwoFactorAuth::MAX_SESSION_AGE;

    my %bodies = (
        $OPTIONS      => {},
        $VERIFICATION => { credential => { response => { clientDataJSON => 'x', authenticatorData => 'x' } } },
    );
    foreach my $url ( sort keys %bodies ) {
        my $session_id = log_in($patron);
        my $session    = C4::Auth::get_session($session_id);
        $session->{_DATA}->{_SESSION_CTIME} = time - $age - 1;
        $session->param( 'lasttime', time );
        $session->flush;
        post( $session_id, $url, $bodies{$url} )->status_is(401)->json_is( '/error_code' => 'login_required' );
    }

    my $password = 'AbcdEFG123';
    $patron->set_password( { password => $password, skip_validation => 1 } );
    $t->post_ok( '//' . $patron->userid . ":$password\@$OPTIONS" => json => {} )->status_is(401);

    $schema->storage->txn_rollback;
};

subtest 'Responses that are not valid' => sub {

    plan tests => 12;

    $schema->storage->txn_begin;

    my $patron     = build_staff_member( {} );
    my $session_id = log_in($patron);

    my $options  = post( $session_id, $OPTIONS )->status_is(200)->tx->res->json;
    my $response = t::lib::Mocks::Authenticator->new->create( $options, { origin => 'https://evil.example.org' } );
    $logger->clear;
    post( $session_id, $VERIFICATION, { credential => $response } )
        ->status_is(400)
        ->json_is( '/error_code' => 'verification_failed' );
    $logger->warn_like( qr/Key not added: .*Origin received/, 'The log tells the reason' );

    $response = t::lib::Mocks::Authenticator->new->create($options);
    post( $session_id, $VERIFICATION, { credential => $response } )->status_is(400);

    post( $session_id, $VERIFICATION, { credential => 'Open Sesame' } )->status_is(400);
    $logger->clear;

    is( $patron->webauthn_credentials->count,   0,          'No key' );
    is( $patron->get_from_storage->auth_method, 'password', 'No two-factor authentication' );

    $schema->storage->txn_rollback;
};

subtest 'Keys are not available' => sub {

    plan tests => 5;

    $schema->storage->txn_begin;

    my $session_id = log_in( build_staff_member( {} ) );

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', $http_staff );
    post( $session_id, $OPTIONS )->status_is(403)->json_is( '/error_code' => 'unavailable' );
    $logger->clear;
    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'disabled' );
    post( $session_id, $OPTIONS )->status_is(401);
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    $schema->storage->txn_rollback;
};

subtest 'A key for the login without a password' => sub {

    plan tests => 29;

    $schema->storage->txn_begin;

    # Library setting when opening the browser, setting on return, staff choice
    foreach my $case ( [ 1, 1, 0 ], [ 1, 1, 1 ], [ 0, 0, 1 ], [ 1, 0, 1 ] ) {
        my ( $start, $finish, $requested ) = @$case;
        my $patron        = build_staff_member( {} );
        my $session_id    = log_in($patron);
        my $authenticator = t::lib::Mocks::Authenticator->new;
        my %body          = ( passwordless => $requested ? Mojo::JSON->true : Mojo::JSON->false );

        t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', $start );
        my $options = post( $session_id, $OPTIONS, \%body )->status_is(200)->json_is(
            '/authenticatorSelection/userVerification' => $start && $requested ? 'required' : 'discouraged',
            'Only offer login without a password if the library allows it'
        )->tx->res->json;
        t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', $finish );
        post( $session_id, $VERIFICATION, { credential => $authenticator->create($options), %body } )->status_is(204);
        is(
            $patron->webauthn_credentials->next->passwordless, $requested && $finish,
            "Passwordless requested: $requested, setting: $start to $finish"
        );
    }

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 1 );
    my $patron = build_staff_member( {} );
    add_key( log_in($patron), t::lib::Mocks::Authenticator->new )->status_is(204);
    is( $patron->webauthn_credentials->next->passwordless, 0, 'Only if the request tells it' );

    $schema->storage->txn_rollback;
};

subtest 'Login without a password' => sub {

    plan tests => 21;

    $schema->storage->txn_begin;

    my $patron = build_staff_member( { auth_method => 'two-factor' } );
    t::lib::Mocks::Authenticator->new->register($patron);

    my $session_id = 'a' x 32;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 0 );
    post( $session_id, $LOGIN )->status_is(403)->json_is( '/error_code' => 'unavailable' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 1 );
    foreach my $id ( $session_id, log_in($patron) ) {
        my $options = post( $id, $LOGIN )->status_is(200)->tx->res->json;
        ok( Koha::WebauthnChallenges->redeem( delete $options->{challenge}, $id ), 'Only for this session' );
        is_deeply(
            $options,
            { rpId => 'staff.example.org', allowCredentials => [], userVerification => 'required' },
            'Nothing about a user'
        );
    }

    post( undef,                    $LOGIN )->status_is(403);
    post( 'not a session',          $LOGIN )->status_is(403);
    post( "$session_id$session_id", $LOGIN )->status_is(403);

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', $http_staff );
    post( $session_id, $LOGIN )->status_is(403);
    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'disabled' );
    post( $session_id, $LOGIN )->status_is(403);
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    $schema->storage->txn_rollback;
};
