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

use CGI;
use JSON qw( encode_json decode_json );
use Mojo::DOM;
use Test::MockModule;
use Test::MockObject;
use Test::More tests => 11;

use Test::NoWarnings;

use t::lib::Mocks;
use t::lib::Mocks::Authenticator;
use t::lib::Mocks::Logger;
use t::lib::TestBuilder;

use C4::Auth;
use Koha::ActionLogs;
use Koha::Auth::TwoFactorAuth;
use Koha::Auth::WebAuthn;
use Koha::Database;
use Koha::WebauthnChallenges;
use Koha::DateUtils qw( dt_from_string );

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
my $logger  = t::lib::Mocks::Logger->new;

$ENV{REMOTE_ADDR} = '127.0.0.1';
t::lib::Mocks::mock_preference( 'AuthFailureLog',                          1 );
t::lib::Mocks::mock_preference( 'SessionStorage',                          'tmp' );       # mysql ends the transaction
t::lib::Mocks::mock_preference( 'StaffLoginRestrictLibraryByIP',           0 );
t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless',     0 );
t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
t::lib::Mocks::mock_preference( 'staffClientBaseURL',                      'https://staff.example.org' );
t::lib::Mocks::mock_config( 'encryption_key', '1234tH1s=t&st' );

my $PASSWORD   = 'correct horse battery staple 1A';
my $LOGIN_PAGE = 'a' x 32;                                                                # ID of its session

# Sends a form to the staff interface. Return the login page variables or, with render,
# its DOM. A completed login returns the user ID and the session.
sub request {
    my ( $session_id, %form ) = @_;
    my $interface = delete $form{interface}      // 'intranet';
    my $method    = delete $form{request_method} // 'POST';
    my $render    = delete $form{render};

    my $query = Test::MockObject->new;
    $query->mock( 'param',          sub { defined $_[1] ? $form{ $_[1] } : keys %form } );
    $query->mock( 'multi_param',    sub { $form{ $_[1] } } );
    $query->mock( 'cookie',         sub { $session_id } );
    $query->mock( 'request_method', sub { $method } );

    my ( $userid, undef, $new_session_id, undef, $template ) =
        C4::Auth::checkauth( $query, 0, { catalogue => 1 }, $interface, undef, undef, { do_not_print => 1 } );

    return Mojo::DOM->new( $template->output ) if $render;
    return $template ? $template->{VARS} : { logged_in_as => $userid, sessionID => $new_session_id };
}

# The first step of a login. Returns the variables of the page for the second step.
sub enter_password {
    my ($patron) = @_;
    return request( undef, login_userid => $patron->userid, login_password => $PASSWORD );
}

# The second step of a login with a passkey or security key
sub use_key {
    my ( $page, $response ) = @_;
    return request( $page->{sessionID}, webauthn_response => encode_json($response), koha_login_context => 'intranet' );
}

# What the button on the login page sends
sub passkey_form {
    my ( $authenticator, $changes ) = @_;
    my $options = Koha::Auth::WebAuthn->new->login_options( { session_id => $LOGIN_PAGE } );
    return (
        login_passkey      => encode_json( $authenticator->get( $options, $changes ) ),
        login_op           => 'cud-login',
        koha_login_context => 'intranet',
    );
}

# A login without a username and password
sub use_passkey {
    my ( $authenticator, %form ) = @_;
    return request( $LOGIN_PAGE, passkey_form($authenticator), %form );
}

sub is_waiting {
    my ($page) = @_;
    return C4::Auth::get_session( $page->{sessionID} )->param('waiting-for-2FA');
}

sub build_staff_member {
    my $patron = $builder->build_object(
        { class => 'Koha::Patrons', value => { flags => 4, auth_method => 'two-factor', secret => undef } } );
    $patron->set_password( { password => $PASSWORD, skip_validation => 1 } );
    return $patron;
}

sub build_staff_member_with_code {
    my $patron = build_staff_member();
    $patron->encode_secret('nv4v65dpobpxgzldojsxiii')->store;
    return $patron;
}

subtest 'Password and security key' => sub {

    plan tests => 13;

    $schema->storage->txn_begin;

    my $patron        = build_staff_member();
    my $authenticator = t::lib::Mocks::Authenticator->new( { user_verified => 0 } );
    my $credential    = $authenticator->register($patron);

    my $page = enter_password($patron);
    is( $page->{TwoFA_prompt}, 1, 'The password is not enough' );
    is( $page->{accepts_code}, 0, 'There is no field for a code, the patron does not have one' );
    is_deeply(
        $page->{webauthn_options}->{allowCredentials}, [ $credential->descriptor ],
        'The browser is asked for the key of the patron'
    );
    is( is_waiting($page), 1, 'The session waits for the second step' );

    is(
        use_key( $page, $authenticator->get( $page->{webauthn_options} ) )->{logged_in_as}, $patron->userid,
        'Touching the key completes the login'
    );
    is( is_waiting($page), 0, 'The session does not wait any longer' );
    is(
        C4::Auth::get_session( $page->{sessionID} )->param('2FA-method'), 'security_key',
        'The session knows what was used'
    );
    is(
        C4::Auth::get_session( $page->{sessionID} )->param('2FA-key-id'), $credential->id,
        'The profile can identify the key used after the password'
    );
    ok( $credential->discard_changes->last_used_date, 'The key has been used' );

    $page = enter_password($patron);
    is( $page->{TwoFA_prompt},                                            1,     'The next login needs the key again' );
    is( C4::Auth::get_session( $page->{sessionID} )->param('2FA-key-id'), undef, 'No key yet in this login' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'disabled' );
    is( enter_password($patron)->{logged_in_as}, $patron->userid, 'Two-factor authentication is disabled' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    is( Koha::ActionLogs->search( { module => 'AUTH', object => $patron->id } )->count, 0, 'No failures' );

    $schema->storage->txn_rollback;
};

subtest 'Responses that are not valid' => sub {

    $schema->storage->txn_begin;

    my $patron        = build_staff_member();
    my $authenticator = t::lib::Mocks::Authenticator->new;
    $authenticator->register($patron);

    my $colleague                = build_staff_member();
    my $colleagues_authenticator = t::lib::Mocks::Authenticator->new;
    $colleagues_authenticator->register($colleague);

    my %responses = (
        'key of a colleague' => sub { $colleagues_authenticator->get( $_[0]->{webauthn_options} ) },
        'response for another login of the patron' =>
            sub { $authenticator->get( enter_password($patron)->{webauthn_options} ) },
        'response for the login of a colleague' =>
            sub { $authenticator->get( enter_password($colleague)->{webauthn_options} ) },
        'another site' =>
            sub { $authenticator->get( $_[0]->{webauthn_options}, { origin => 'https://evil.example.org' } ) },
        'empty response' => sub { {} },
        'a list'         => sub { [] },
    );

    plan tests => 5 * keys(%responses) + 3;

    foreach my $name ( sort keys %responses ) {
        my $page = enter_password($patron);
        $logger->clear;
        my $next_page = use_key( $page, $responses{$name}->($page) );

        is( $next_page->{invalid_webauthn_response}, 1, "$name: refused" );
        is( is_waiting($page),                       1, 'The session still waits for the second step' );
        isnt(
            $next_page->{webauthn_options}->{challenge}, $page->{webauthn_options}->{challenge},
            'There is a new challenge'
        );
        $logger->warn_like( qr/Passkey or security key of patron ${\$patron->id} refused/, 'The log tells the reason' );
        is(
            use_key( $next_page, $authenticator->get( $next_page->{webauthn_options} ) )->{logged_in_as},
            $patron->userid, 'The right key still works'
        );
    }

    is(
        Koha::ActionLogs->search( { module => 'AUTH', action => 'FAILURE', object => $patron->id } )->count,
        scalar keys %responses, 'Every failure is in the action logs'
    );

    my $page      = enter_password($patron);
    my $next_page = request( $page->{sessionID}, webauthn_response => 'Open Sesame' );
    is( is_waiting($page),    1,     'A response that is not JSON is refused as well' );
    is( $next_page->{INPUTS}, undef, 'It is not sent again' );
    $logger->clear;

    $schema->storage->txn_rollback;
};

subtest 'Messages and next steps on the login page' => sub {
    plan tests => 15;
    $schema->storage->txn_begin;
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 1 );
    my $patron = build_staff_member();
    my $key    = t::lib::Mocks::Authenticator->new;
    $key->register( $patron, { passwordless => 0 } );

    my $login   = request( undef, request_method => 'GET' );
    my $id      = $login->{sessionID};
    my $options = Koha::Auth::WebAuthn->new->login_options( { session_id => $id } );
    my $dom     = request(
        $id, login_passkey => encode_json( $key->get($options) ), login_op => 'cud-login',
        koha_login_context => 'intranet', render => 1
    );
    is( $dom->find('#login_error')->size, 1, 'Just one explanation for a key that needs a password' );
    like(
        $dom->find('#login_error')->map('all_text')->join(' '), qr/Please enter your username and password/,
        'The page explains how to log in'
    );
    ok( $dom->at('title')->all_text !~ /Session timed out/, 'The login page was fresh' );

    my $page = enter_password($patron);
    my $opts = $page->{webauthn_options};
    Koha::WebauthnChallenges->find( { challenge => $opts->{challenge} } )->expires( time - 1 )->store;
    $dom = request(
        $page->{sessionID}, webauthn_response => encode_json( $key->get($opts) ),
        koha_login_context => 'intranet', render => 1
    );
    like( $dom->at('#login_error')->all_text, qr/Please try again/, 'A key prompt can expire' );
    ok( $dom->at('#login_error[role="alert"]'), 'The failure is announced' );
    ok( $dom->at('#use_webauthn.focus'),        'Staff can try the key again' );
    ok(
        $dom->at('#use_webauthn[aria-describedby="webauthn_help"]') && $dom->at('#webauthn_help'),
        'Staff who can only use a key have a recovery hint'
    );
    my $retry = decode_json( $dom->at('#use_webauthn')->attr('data-options') );
    is(
        use_key( $page, $key->get($retry) )->{logged_in_as}, $patron->userid,
        'The next attempt works'
    );

    $page = enter_password($patron);
    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://new.example.org' );
    $dom = request(
        $page->{sessionID}, webauthn_response => encode_json( $key->get( $page->{webauthn_options} ) ),
        koha_login_context => 'intranet', render => 1
    );
    like( $dom->at('#login_error')->all_text, qr/can be used at this address/, 'Explain the change of site' );
    ok( !$dom->at('#use_webauthn'), 'No retry without a usable key' );
    ok( $dom->at('#logout'),        'Staff can cancel' );
    t::lib::Mocks::mock_preference( 'staffClientBaseURL',                  'https://staff.example.org' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 0 );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',             'enforced' );
    my $new_staff = build_staff_member();
    $new_staff->auth_method('password')->store;
    my $setup = enter_password($new_staff);
    $dom = request( $setup->{sessionID}, request_method => 'GET', render => 1 );
    ok( $setup->{TwoFA_setup} && $dom->at('#loginform #userid'), 'Leaving setup starts a new login' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' );
    t::lib::Mocks::mock_preference( 'staffClientBaseURL',      q{} );
    $dom = request( undef, login_userid => $new_staff->userid, login_password => $PASSWORD, render => 1 );
    ok( $dom->at('#login_error[role="alert"]'),    'Setup explains why no method is available' );
    ok( !$dom->at('#add_webauthn, #register-2FA'), 'No unusable registration controls' );
    ok( $dom->at('#logout'),                       'Staff can leave setup' );
    t::lib::Mocks::mock_preference( 'staffClientBaseURL',      'https://staff.example.org' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );
    $logger->clear;
    $schema->storage->txn_rollback;
};

subtest 'Code and security key' => sub {

    plan tests => 9;

    $schema->storage->txn_begin;

    my $patron        = build_staff_member_with_code();
    my $authenticator = t::lib::Mocks::Authenticator->new;
    $authenticator->register($patron);

    my $page = enter_password($patron);
    my $dom  = request( undef, login_userid => $patron->userid, login_password => $PASSWORD, render => 1 );
    ok( $dom->at('#otp_token') && !$dom->at('#webauthn_help'), 'The code is the alternative to the key' );
    is( $page->{accepts_code}, 1, 'The patron can use a code' );
    ok( $page->{webauthn_options}, 'The patron can use the key' );

    my $code = Koha::Auth::TwoFactorAuth->new( { patron => $patron } )->code;
    is( request( $page->{sessionID}, otp_token => $code )->{logged_in_as}, $patron->userid, 'Login with the code' );
    is( C4::Auth::get_session( $page->{sessionID} )->param('2FA-method'),  'otp', 'The session knows what was used' );
    is( C4::Auth::get_session( $page->{sessionID} )->param('2FA-key-id'),  undef, 'No key was used with a code' );

    $page = enter_password($patron);
    is(
        use_key( $page, $authenticator->get( $page->{webauthn_options} ) )->{logged_in_as}, $patron->userid,
        'Login with the key'
    );

    $patron->secret(undef)->store;
    $page = enter_password($patron);
    is( request( $page->{sessionID}, otp_token => $code )->{invalid_otp_token}, 1, 'No code without a secret' );
    is( is_waiting($page),                                                      1, 'The login is not complete' );

    $schema->storage->txn_rollback;
};

subtest 'Cancel setup after a code has been accepted' => sub {
    plan tests => 6;

    $schema->storage->txn_begin;
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' );
    my $patron = build_staff_member_with_code();
    my $page   = enter_password($patron);
    my $code   = Koha::Auth::TwoFactorAuth->new( { patron => $patron } )->code;
    my $setup  = request( $page->{sessionID}, otp_token => $code, render => 1 );
    ok( $setup->at('#login [role=status]'),     'Setup acknowledges the code' );
    ok( $setup->at('#add_webauthn'),            'Staff can add the required key' );
    ok( $setup->at('#webauthn_nickname.focus'), 'Keyboard focus starts in the key name field' );
    ok( !$setup->at('#registration-form'),      'No app is offered for a hardware key requirement' );
    my $cancel = $setup->at('#logout')->attr('href');
    is( $cancel, '/cgi-bin/koha/mainpage.pl?logout.x=1', 'Cancel returns to the login page' );
    my $login = request( $page->{sessionID}, request_method => 'GET', 'logout.x' => 1, render => 1 );
    ok( $login->at('#loginform #userid'), 'The login form is available again' );

    $schema->storage->txn_rollback;
};

subtest 'Only some methods are sufficient' => sub {

    plan tests => 19;

    $schema->storage->txn_begin;

    my $patron  = build_staff_member_with_code();
    my $passkey = t::lib::Mocks::Authenticator->new( { transports => ['internal'] } );
    my $key     = t::lib::Mocks::Authenticator->new;
    my $code    = Koha::Auth::TwoFactorAuth->new( { patron => $patron } )->code;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_passkey' );

    my $page = enter_password($patron);
    is( $page->{accepts_code}, 1, 'The patron has nothing better than a code' );
    my $next_page = request( $page->{sessionID}, otp_token => $code );
    is( $next_page->{TwoFA_setup},      1,     'The code is not enough to log in, a passkey is needed' );
    is( $next_page->{confirmed_method}, 'otp', 'Setup can acknowledge the accepted code' );
    ok( $next_page->{policy}->can_add('passkey'), 'The patron can add one' );
    is( is_waiting($page), 0, 'The second step is done' );
    is(
        ( C4::Auth::check_cookie_auth( $page->{sessionID}, undef ) )[0], 'setup-additional-auth-needed',
        'The login is not complete'
    );

    $passkey->register($patron);
    is(
        ( C4::Auth::check_cookie_auth( $page->{sessionID}, undef ) )[0], 'setup-additional-auth-needed',
        'It is not enough to own a passkey'
    );

    $page = enter_password($patron);
    is( $page->{accepts_code}, 0, 'The patron has something better than a code' );
    is( request( $page->{sessionID}, otp_token => $code )->{invalid_otp_token}, 1, 'The code is refused' );
    is( is_waiting($page),                                                      1, 'The session still waits' );
    $page = enter_password($patron);
    is(
        use_key( $page, $passkey->get( $page->{webauthn_options} ) )->{logged_in_as}, $patron->userid,
        'The passkey completes the login'
    );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' );

    $page      = enter_password($patron);
    $next_page = use_key( $page, $passkey->get( $page->{webauthn_options} ) );
    is( $next_page->{TwoFA_setup},      1,         'The passkey is not enough to log in, a hardware key is needed' );
    is( $next_page->{confirmed_method}, 'passkey', 'Setup can acknowledge the verified passkey' );
    ok( $next_page->{policy}->can_add('security_key'), 'The patron can add one' );
    ok( !$next_page->{policy}->can_add('passkey'),     'The patron cannot add another passkey' );

    my $credential = $key->register($patron);
    $page = enter_password($patron);
    is_deeply(
        $page->{webauthn_options}->{allowCredentials}, [ $credential->descriptor ],
        'The browser is only asked for the hardware key'
    );
    is(
        use_key( $page, $passkey->get( $page->{webauthn_options} ) )->{invalid_webauthn_response}, 1,
        'The passkey is refused'
    );
    $logger->clear;
    is( is_waiting($page), 1, 'The session still waits' );
    $page = enter_password($patron);
    is(
        use_key( $page, $key->get( $page->{webauthn_options} ) )->{logged_in_as}, $patron->userid,
        'The hardware key completes the login'
    );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    $schema->storage->txn_rollback;
};

subtest 'None of the keys can be used' => sub {

    plan tests => 5;

    $schema->storage->txn_begin;

    my $patron        = build_staff_member();
    my $authenticator = t::lib::Mocks::Authenticator->new;
    $authenticator->register($patron);

    my $page = enter_password($patron);
    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://new.example.org' );

    my $next_page = use_key( $page, $authenticator->get( $page->{webauthn_options} ) );
    is( $next_page->{invalid_webauthn_response}, 1, 'The address has changed after the password was entered' );
    $logger->clear;

    $page = enter_password($patron);
    is( $page->{TwoFA_prompt},     1,     'The password is still not enough' );
    is( $page->{webauthn_options}, undef, 'The browser is not asked for a key' );
    is( $page->{accepts_code},     0,     'There is no field for a code' );
    is( is_waiting($page),         1,     'The login is not complete' );

    $schema->storage->txn_rollback;
};

subtest 'Login without a password' => sub {

    plan tests => 16;

    $schema->storage->txn_begin;

    my $patron     = build_staff_member();
    my $passkey    = t::lib::Mocks::Authenticator->new( { transports => ['internal'] } );
    my $credential = $passkey->register($patron);

    my $page = use_passkey($passkey);
    is( $page->{login},           1,     'The password is needed by default' );
    is( $page->{passkey_login},   0,     'There is no button for a passkey' );
    is( $page->{invalid_passkey}, undef, 'The response is not even looked at' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 1 );
    t::lib::Mocks::mock_preference( 'AuthSuccessLog',                      1 );
    t::lib::Mocks::mock_preference( 'FailedLoginAttempts',                 5 );
    $patron->login_attempts(2)->store;
    is( request(undef)->{passkey_login}, 1, 'There is a button' );

    my $login = use_passkey($passkey);
    is( $login->{logged_in_as},                   $patron->userid, 'The passkey is enough' );
    is( $patron->discard_changes->login_attempts, 0,               'Wrong passwords do not count any longer' );
    my $session = C4::Auth::get_session( $login->{sessionID} );
    is( $session->param('number'),     $patron->id,     'The session of the owner' );
    is( $session->param('2FA-method'), 'passkey',       'The session knows what was used' );
    is( $session->param('2FA-key-id'), $credential->id, 'The profile can identify the key used without a password' );
    is( ( C4::Auth::check_cookie_auth( $login->{sessionID}, undef ) )[0], 'ok', 'The login is complete' );
    is(
        Koha::ActionLogs->search( { module => 'AUTH', action => 'SUCCESS', object => $patron->id } )->count,
        1, 'It is in the action logs'
    );

    my $colleague = build_staff_member();
    is(
        use_passkey( $passkey, login_userid => $colleague->userid, login_password => $PASSWORD )->{logged_in_as},
        $patron->userid, 'The passkey tells who the user is, not the form'
    );

    $patron->flags(1)->store;
    my $library = $builder->build_object( { class => 'Koha::Libraries' } );
    $login = use_passkey( $passkey, branch => $library->id );
    is( C4::Auth::get_session( $login->{sessionID} )->param('branch'), $library->id, 'The library can be selected' );
    $patron->flags(4)->store;

    is( use_passkey( $passkey, interface      => 'opac' )->{login}, 1, 'Not in the OPAC' );
    is( use_passkey( $passkey, request_method => 'GET' )->{login},  1, 'Not with a link' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' );
    my $key = t::lib::Mocks::Authenticator->new;
    $key->register($patron);
    is( use_passkey($key)->{logged_in_as}, $patron->userid, 'A hardware key if this is required' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enabled' );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 0 );
    t::lib::Mocks::mock_preference( 'AuthSuccessLog',                      0 );

    $schema->storage->txn_rollback;
};

subtest 'No login without a password' => sub {

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 1 );

    my $library   = $builder->build_object( { class => 'Koha::Libraries', value => { branchip => '10.0.0.*' } } );
    my $yesterday = dt_from_string->subtract( days => 1 )->ymd;

    # Who cannot log in and what the login page tells
    my %tests = (
        'account locked'   => [ 'too_many_login_attempts', sub { $_[0]->login_attempts(-1)->store } ],
        'password expired' => [ 'password_has_expired',    sub { $_[0]->password_expiration_date($yesterday)->store } ],
        'anonymous patron' =>
            [ 'is_anonymous_patron', sub { t::lib::Mocks::mock_preference( 'AnonymousPatron', $_[0]->id ) } ],
        'not a staff member' => [ 'nopermission', sub { $_[0]->flags(0)->store } ],
        'wrong library'      => [
            'wrongip',
            sub {
                t::lib::Mocks::mock_preference( 'StaffLoginRestrictLibraryByIP', 1 );
                $_[0]->branchcode( $library->id )->store;
            }
        ],
        'no username' => [ 'invalid_passkey', sub { $_[0]->_result->update( { userid => undef } ) } ],
        'something stronger is required' => [
            'invalid_passkey',
            sub { t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced_security_key' ) }
        ],
        'for superlibrarians only' => [
            'invalid_passkey',
            sub {
                t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'disabled' );
                t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'enforced' );
            }
        ],
        'two-factor authentication has been reset' => [ 'invalid_passkey', sub { $_[0]->reset_2fa } ],
        'the address has changed'                  => [
            'invalid_passkey',
            sub { $_[0]->webauthn_credentials->update( { rp_id => 'old.example.org' } ) }
        ],
    );

    plan tests => 2 * keys(%tests) + 8;

    foreach my $name ( sort keys %tests ) {
        my ( $message, $prepare ) = @{ $tests{$name} };

        my $patron  = build_staff_member();
        my $passkey = t::lib::Mocks::Authenticator->new( { transports => ['internal'] } );
        $passkey->register($patron);
        $prepare->($patron);

        my $page = use_passkey($passkey);
        is( $page->{logged_in_as}, undef, "$name: refused" );
        ok( $page->{$message}, "The page tells the reason ($message)" );

        t::lib::Mocks::mock_preference( 'AnonymousPatron',                         0 );
        t::lib::Mocks::mock_preference( 'StaffLoginRestrictLibraryByIP',           0 );
        t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
        t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
    }

    my $patron  = build_staff_member();
    my $passkey = t::lib::Mocks::Authenticator->new( { transports => ['internal'] } );
    $passkey->register($patron);

    $logger->clear;
    my %form = passkey_form( $passkey, { user_verified => 0 } );
    is( request( $LOGIN_PAGE, %form )->{invalid_passkey}, 1, 'The user was not verified' );
    $logger->warn_like( qr/Login with a passkey or security key refused/, 'The log tells the reason' );

    %form = passkey_form($passkey);
    is( request( 'b' x 32, %form )->{invalid_passkey}, 1, 'The response is for another session' );
    is( request( undef,    %form )->{invalid_passkey}, 1, 'There is no session' );

    my $failures = Koha::ActionLogs->search( { module => 'AUTH', action => 'FAILURE', object => 0 } );
    my $count    = $failures->count;
    my $locked   = build_staff_member()->login_attempts(-1)->store;
    my $page     = request( $LOGIN_PAGE, login_passkey => 'Open Sesame', login_userid => $locked->userid );
    is( $page->{invalid_passkey},         1,          'Not a response at all' );
    is( $page->{too_many_login_attempts}, undef,      'The page does not tell anything about the user in the form' );
    is( $failures->count,                 $count + 1, 'The failure is in the action logs' );
    is( $page->{INPUTS},                  undef,      'The response is not sent again' );
    $logger->clear;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 0 );

    $schema->storage->txn_rollback;
};

subtest 'The page after a login without a password' => sub {

    plan tests => 7;

    $schema->storage->txn_begin;

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 1 );

    my $patron  = build_staff_member();
    my $passkey = t::lib::Mocks::Authenticator->new;
    $passkey->register($patron);

    my $auth = Test::MockModule->new('C4::Auth');
    $auth->mock( 'safe_exit', sub { die "The request ends here\n" } );

    # Returns the HTTP headers and the user ID
    my $log_in = sub {
        my (%form) = @_;
        local $ENV{HTTP_COOKIE}    = "CGISESSID=$LOGIN_PAGE";
        local $ENV{PATH_INFO}      = '/edit/3';
        local $ENV{REQUEST_METHOD} = 'POST';
        local $ENV{SCRIPT_NAME}    = '/cgi-bin/koha/admin/record_sources.pl';
        my $query = CGI->new( { passkey_form($passkey), %form } );

        my $headers = q{};
        local *STDOUT;
        open STDOUT, '>', \$headers or die $!;
        my ($userid) = eval { C4::Auth::checkauth( $query, 0, { catalogue => 1 }, 'intranet' ) };
        die $@ if $@ && $@ ne "The request ends here\n";
        close STDOUT;
        return ( $headers, $userid );
    };

    my ($headers) = $log_in->( op => 'list', q => 'Björk', login_userid => q{}, branch => q{}, csrf_token => 'x' );
    like( $headers, qr{^Status: 303}m, 'There is a redirect' );
    my $localhost = t::lib::Mocks::Authenticator->http_origin('localhost');
    like( $headers, qr{^Location: (?:\Q$localhost\E)?/cgi-bin/koha/admin/record_sources\.pl/edit/3\?}m, 'Same page' );
    my ($query_string) = $headers =~ /^Location: [^?]+\?(\S+)/m;
    is_deeply(
        [ sort split /&/, $query_string ], [ 'op=list', 'q=Bj%C3%B6rk' ],
        'Without what belongs to the login'
    );

    ( $headers, my $userid ) = $log_in->( op => 'cud-add', name => 'Ada' );
    is( $headers, q{},             'An operation that was interrupted by the login continues' );
    is( $userid,  $patron->userid, 'The user is logged in' );

    t::lib::Mocks::mock_config( 'useshibboleth', 1 );
    t::lib::Mocks::mock_preference( 'staffShibOnly', 1 );
    $auth->mock( 'shib_ok',        sub { 1 } );
    $auth->mock( 'get_login_shib', sub { q{} } );
    $auth->mock( 'login_shib_url', sub { 'https://staff.example.org/Shibboleth.sso/Login' } );
    ( $headers, $userid ) = $log_in->( op => 'list' );
    like( $headers, qr{^Location: \S+/Shibboleth\.sso/Login}m, 'A passkey is refused if only Shibboleth is allowed' );
    is( $userid, undef, 'The user is not logged in' );
    t::lib::Mocks::mock_config( 'useshibboleth', 0 );
    t::lib::Mocks::mock_preference( 'staffShibOnly', 0 );

    t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationPasswordless', 0 );

    $schema->storage->txn_rollback;
};
