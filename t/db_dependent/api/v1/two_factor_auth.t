#!/usr/bin/env perl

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

use Test::More tests => 6;
use Test::NoWarnings;
use Test::Mojo;
use Test::MockModule;

use t::lib::TestBuilder;
use t::lib::Mocks;

use Koha::Database;
use Koha::Notice::Messages;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

# FIXME: sessionStorage defaults to mysql, but it seems to break transaction handling
# this affects the other REST api tests
t::lib::Mocks::mock_preference( 'SessionStorage', 'tmp' );

my $remote_address = '127.0.0.1';
my $t              = Test::Mojo->new('Koha::REST::V1');

my $mocked_koha_email = Test::MockModule->new('Koha::Email');
$mocked_koha_email->mock(
    'send_or_die',
    sub {
        return 1;
    }
);

subtest 'registration and verification' => sub {

    plan tests => 22;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => {
                flags => 20,    # Staff access and Patron info
            }
        }
    );

    # Not authenticated yet - 401
    my $session = C4::Auth::get_session('');
    $session->param( 'ip',       '127.0.0.1' );
    $session->param( 'lasttime', time() );
    $session->flush;

    my $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(401);

    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration/verification" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(401);

    # Authenticated - can register
    $session->param( 'number', $patron->borrowernumber );
    $session->param( 'id',     $patron->userid );
    $session->flush;

    $patron->auth_method('password');
    $patron->secret(undef);
    $patron->store;

    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(201);
    my $secret32 = $t->tx->res->json->{secret32};

    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration/verification" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(400);    # Missing parameter

    my $auth     = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret32 => $secret32 } );
    my $pin_code = $auth->code;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration/verification" => form =>
            { secret32 => $secret32, pin_code => $pin_code } );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(204);

    $patron = $patron->get_from_storage;
    is( $patron->auth_method, 'two-factor' );
    isnt( $patron->secret, undef );

    $patron->auth_method('password');
    $patron->secret(undef);
    $patron->store;

    # Setting up 2FA - can register
    $session->param( 'waiting-for-2FA-setup', 1 );
    $session->flush;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(201);
    $secret32 = $t->tx->res->json->{secret32};

    $auth     = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret32 => $secret32 } );
    $pin_code = $auth->code;
    $tx       = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration/verification" => form =>
            { secret32 => $secret32, pin_code => $pin_code } );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(204);

    $patron = $patron->get_from_storage;
    is( $patron->auth_method, 'two-factor' );
    isnt( $patron->secret, undef );

    # 2FA already enabled - cannot register again
    $patron->auth_method('two-factor');
    $patron->encode_secret("nv4v65dpobpxgzldojsxiii");
    $patron->store;

    $session->param( 'waiting-for-2FA-setup', undef );
    $session->flush;

    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(401);

    $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration/verification" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(401);

    $schema->storage->txn_rollback;
};

subtest 'Prevent overwriting an existing secret' => sub {

    plan tests => 6;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );
    t::lib::Mocks::mock_preference( 'RESTBasicAuth',           1 );

    my $password = 'AbcdEFG123';
    my $patron   = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 20 }    # Staff access and Patron info
        }
    );
    $patron->set_password( { password => $password, skip_validation => 1 } );
    $patron->auth_method('two-factor');
    $patron->encode_secret("nv4v65dpobpxgzldojsxiii");
    $patron->store;
    my $original_secret = $patron->secret;
    my $userid          = $patron->userid;

    # Knowing only the password must not be enough to re-register 2FA and overwrite the existing secret
    my $tx = $t->ua->build_tx( POST => "//$userid:$password\@/api/v1/auth/two-factor/registration" );
    $t->request_ok($tx)->status_is(401);

    $tx = $t->ua->build_tx( POST => "//$userid:$password\@/api/v1/auth/two-factor/registration/verification" );
    $t->request_ok($tx)->status_is(401);

    $patron = $patron->get_from_storage;
    is( $patron->auth_method, 'two-factor',     'auth_method is unchanged' );
    is( $patron->secret,      $original_secret, 'secret is unchanged' );

    $schema->storage->txn_rollback;
};

subtest 'The patron has a passkey or security key' => sub {

    plan tests => 27;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',              'enabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 1 );

    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => { flags => 4, auth_method => 'two-factor', secret => undef, email => 'ada@example.org' }
        }
    );

    my $session = C4::Auth::get_session('');
    $session->param( 'number',   $patron->id );
    $session->param( 'id',       $patron->userid );
    $session->param( 'ip',       $remote_address );
    $session->param( 'lasttime', time );

    # A key alone does not provide a code to send by email.
    $session->param( 'waiting-for-2FA', 1 );
    $session->flush;
    my $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(403)->json_is( { error => 'code_not_accepted' } );

    $session->clear('waiting-for-2FA');
    $session->flush;
    my $post = sub {
        my ( $url, $form ) = @_;
        my $tx = $t->ua->build_tx( POST => "/api/v1/auth/two-factor/registration$url", form => $form // {} );
        $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
        $tx->req->env( { REMOTE_ADDR => $remote_address } );
        return $t->request_ok($tx);
    };

    foreach my $url ( q{}, '/', '/verification', '/verification/', '/email', '/email/verification' ) {
        $post->($url)->status_is(401);
    }

    $session->param( '2FA-method', 'security_key' );
    $session->flush;
    my $secret32 = $post->(q{})->status_is(201)->tx->res->json->{secret32};
    my $pin_code = Koha::Auth::TwoFactorAuth->new( { patron => $patron, secret32 => $secret32 } )->code;
    $post->( '/verification', { secret32 => $secret32, pin_code => $pin_code } )->status_is(204);
    is( $patron->get_from_storage->decoded_secret, $secret32, 'An app can be added after a login with the key' );

    foreach my $url ( q{}, '/verification' ) {
        $post->( $url, { secret32 => $secret32, pin_code => $pin_code } )->status_is(401);
    }
    is( $patron->get_from_storage->decoded_secret, $secret32, 'It is not replaced' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'disabled' );
    $patron->set( { auth_method => 'password', secret => undef } )->store;
    $post->(q{})->status_is(401);

    $schema->storage->txn_rollback;
};

subtest 'email registration and verification' => sub {

    plan tests => 38;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',              'enabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 1 );

    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => {
                flags       => 20,
                email       => 'to@example.org',
                auth_method => 'password',
                secret      => undef,
            }
        }
    );
    $patron->library->set(
        {
            branchemail      => 'from@example.org',
            branchreturnpath => undef,
            branchreplyto    => undef,
        }
    )->store;

    my $session = C4::Auth::get_session('');
    $session->param( 'ip',       '127.0.0.1' );
    $session->param( 'lasttime', time() );
    $session->flush;

    my $post = sub {
        my ( $url, $form ) = @_;
        my $tx = $t->ua->build_tx( POST => $url, ( $form ? ( form => $form ) : () ) );
        $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
        $tx->req->env( { REMOTE_ADDR => $remote_address } );
        return $t->request_ok($tx);
    };

    my $start  = '/api/v1/auth/two-factor/registration/email';
    my $verify = '/api/v1/auth/two-factor/registration/email/verification';

    # Not authenticated yet
    $post->($start)->status_is(401);
    $post->($verify)->status_is(401);

    $session->param( 'number', $patron->borrowernumber );
    $session->param( 'id',     $patron->userid );
    $session->flush;

    # Email fallback disabled
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 0 );
    $post->($start)->status_is(403)->json_is( { error => 'email_fallback_disabled' } );
    $post->( $verify, { pin_code => '123456' } )->status_is(403)->json_is( { error => 'email_fallback_disabled' } );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 1 );

    # Nothing pending yet
    $post->( $verify, { pin_code => '123456' } )->status_is(400)->json_is( { error => 'no_pending_registration' } );

    # No email address
    $patron->set( { email => undef, emailpro => undef, B_email => undef } )->store;
    $post->($start)->status_is(400)->json_is( { error => 'no_email' } );
    $patron->email('to@example.org')->store;

    # Capture the generated code before the notice is redacted.
    my $letters = Test::MockModule->new('C4::Letters');
    my $prepare = \&C4::Letters::GetPreparedLetter;
    my $pin_code;
    $letters->mock(
        'GetPreparedLetter',
        sub {
            my %params = @_;
            $pin_code = $params{substitute}->{otp_token} if $params{letter_code} eq '2FA_OTP_TOKEN';
            return $prepare->(@_);
        }
    );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailCodeValidity', 5 );
    $post->($start)->status_is(200);

    # A code was just sent: wait before asking for another one
    $post->($start)->status_is(429)->json_is( { error => 'too_many_requests' } );

    $session = C4::Auth::get_session( $session->id );
    my $pending = $session->param('2FA-email-code');
    ok( $pending,                    'Registration is pending in the session' );
    ok( $pin_code =~ /\A[0-9]{6}\z/, 'Six-digit code sent' );
    is( $patron->get_from_storage->auth_method, 'password', 'Not enabled before verification' );

    # Wrong code
    my $wrong_code = $pin_code eq '000000' ? '000001' : '000000';
    $post->( $verify, { pin_code => $wrong_code } )->status_is(400)->json_is( { error => 'Invalid pin' } );
    is( $patron->get_from_storage->auth_method, 'password', 'Still not enabled' );

    # The emailed code remains valid after the first minute.
    $pending->{expires} -= 60;
    $session->param( '2FA-email-code', $pending );
    $session->flush;
    $post->( $verify, { pin_code => $pin_code } )->status_is(204);

    $patron = $patron->get_from_storage;
    is( $patron->auth_method, 'two-factor', 'auth_method is two-factor' );
    ok( $patron->decoded_secret, 'A secret has been stored on enrolment' );
    $session = C4::Auth::get_session( $session->id );
    is( $session->param('2FA-email-code'), undef, 'Email code consumed on enrolment' );
    is(
        Koha::Notice::Messages->search( { borrowernumber => $patron->borrowernumber, letter_code => '2FA_ENABLE' } )
            ->count,
        1, '2FA_ENABLE notice queued'
    );

    # 2FA already enabled - cannot register again
    $post->($start)->status_is(401);
    $post->( $verify, { pin_code => $pin_code } )->status_is(401);

    $schema->storage->txn_rollback;
};

subtest 'send_otp_token' => sub {

    plan tests => 20;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',              'enabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 1 );

    my $patron = $builder->build_object(
        {
            class => 'Koha::Patrons',
            value => {
                flags => 20,    # Staff access and Patron info
            }
        }
    );

    my $session = C4::Auth::get_session('');
    $session->param( 'ip',       '127.0.0.1' );
    $session->param( 'lasttime', time() );
    $session->flush;

    my $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );

    # Session is still anonymous, no borrowernumber yet: Unauthorized
    $t->request_ok($tx)->status_is(401);

    # Patron is partially authenticated (credentials correct)
    $session->param( 'number',          $patron->borrowernumber );
    $session->param( 'id',              $patron->userid );
    $session->param( 'waiting-for-2FA', 1 );
    $session->flush;

    $patron->library->set(
        {
            branchemail      => 'from@example.org',
            branchreturnpath => undef,
            branchreplyto    => undef,
        }
    )->store;
    $patron->auth_method('two-factor');
    $patron->encode_secret("nv4v65dpobpxgzldojsxiii");
    $patron->email(undef);
    $patron->store;

    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );

    # Invalid email
    $t->request_ok($tx)->status_is(400)->json_is( { error => 'email_not_sent' } );

    $patron->email('to@example.org')->store;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );

    # Everything is ok, the email will be sent
    $t->request_ok($tx)->status_is(200);

    # A code was just sent: wait before asking for another one
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(429)->json_is( { error => 'too_many_requests' } );

    # Cooldown elapsed
    $session = C4::Auth::get_session( $session->id );
    $session->param( '2FA-email-sent-at', time - Koha::Auth::TwoFactorAuth::EMAIL_COOLDOWN - 1 );
    $session->flush;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(200);

    # Email fallback disabled: refused and nothing is sent
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 0 );
    my $queued = Koha::Notice::Messages->search( { borrowernumber => $patron->borrowernumber } )->count;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(403)->json_is( { error => 'email_fallback_disabled' } );
    is(
        Koha::Notice::Messages->search( { borrowernumber => $patron->borrowernumber } )->count,
        $queued, 'No message was queued'
    );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationEmailFallback', 1 );

    # Change flags: not enough authorization anymore
    $patron->flags(16)->store;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );
    $t->request_ok($tx)->status_is(403);
    $patron->flags(20)->store;

    # Patron is fully authenticated, cannot request a token again
    $session->param( 'waiting-for-2FA', 0 );
    $session->flush;
    $tx = $t->ua->build_tx( POST => "/api/v1/auth/otp/token_delivery" );
    $tx->req->cookies( { name => 'CGISESSID', value => $session->id } );
    $tx->req->env( { REMOTE_ADDR => $remote_address } );

    $t->request_ok($tx)->status_is(401);

    $schema->storage->txn_rollback;
};

1;
