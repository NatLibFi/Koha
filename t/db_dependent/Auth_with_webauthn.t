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

use JSON qw( encode_json decode_json );
use Mojo::DOM;
use Test::MockObject;
use Test::More tests => 8;

use Test::NoWarnings;

use t::lib::Mocks;
use t::lib::Mocks::Authenticator;
use t::lib::Mocks::Logger;
use t::lib::TestBuilder;

use C4::Auth;
use Koha::ActionLogs;
use Koha::Auth::TwoFactorAuth;
use Koha::Database;
use Koha::WebauthnChallenges;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
my $logger  = t::lib::Mocks::Logger->new;

$ENV{REMOTE_ADDR} = '127.0.0.1';
t::lib::Mocks::mock_preference( 'AuthFailureLog',                          1 );
t::lib::Mocks::mock_preference( 'SessionStorage',                          'tmp' );       # mysql ends the transaction
t::lib::Mocks::mock_preference( 'StaffLoginRestrictLibraryByIP',           0 );
t::lib::Mocks::mock_preference( 'TwoFactorAuthentication',                 'enabled' );
t::lib::Mocks::mock_preference( 'TwoFactorAuthenticationAsSuperlibrarian', 'inherit' );
t::lib::Mocks::mock_preference( 'staffClientBaseURL',                      'https://staff.example.org' );
t::lib::Mocks::mock_config( 'encryption_key', '1234tH1s=t&st' );

my $PASSWORD = 'correct horse battery staple 1A';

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
    plan tests => 12;
    $schema->storage->txn_begin;
    my $patron = build_staff_member();
    my $key    = t::lib::Mocks::Authenticator->new;
    $key->register($patron);

    my $page = enter_password($patron);
    my $opts = $page->{webauthn_options};
    Koha::WebauthnChallenges->find( { challenge => $opts->{challenge} } )->expires( time - 1 )->store;
    my $dom = request(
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
    t::lib::Mocks::mock_preference( 'staffClientBaseURL',      'https://staff.example.org' );
    t::lib::Mocks::mock_preference( 'TwoFactorAuthentication', 'enforced' );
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
