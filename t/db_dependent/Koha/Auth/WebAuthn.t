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

use JSON;
use MIME::Base64 qw( decode_base64url encode_base64url );
use Test::Exception;
use Test::More tests => 8;

use Test::NoWarnings;

use t::lib::Mocks;
use t::lib::Mocks::Authenticator;
use t::lib::TestBuilder;

use Koha::Auth::WebAuthn;
use Koha::Database;
use Koha::WebauthnChallenges;
use Koha::WebauthnCredentials;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

my $SESSION = 'a' x 32;

# Everything that is refused has the same exception, only the log knows the reason
sub refused {
    my ($reason) = @_;
    return qr/\AException 'Koha::Exceptions::WebAuthn::VerificationFailed' thrown '$reason/;
}

my $http_staff = t::lib::Mocks::Authenticator->http_origin('staff.example.org');

subtest 'new() tests' => sub {

    $schema->storage->txn_begin;

    my $localhost  = t::lib::Mocks::Authenticator->http_origin('localhost:8081');
    my $local_site = t::lib::Mocks::Authenticator->http_origin('kohadev-intra.localhost');
    my $nonlocal   = t::lib::Mocks::Authenticator->http_origin('localhost.evil.org');
    my @supported  = (
        [ 'https://staff.example.org',       'https://staff.example.org' ],
        [ 'HTTPS://Staff.Example.org:443/',  'https://staff.example.org' ],
        [ 'https://staff.example.org:8443',  'https://staff.example.org:8443' ],
        [ 'https://example.org/intranet',    'https://example.org' ],
        [ 'https://henkilökunta.example.fi', 'https://xn--henkilkunta-wfb.example.fi' ],
        [ $localhost,                        $localhost ],
        [ $local_site,                       $local_site ],
    );
    my @unsupported = (
        q{},                   undef,
        'staff.example.org',   $http_staff,
        'https://192.168.0.1', 'https://[::1]',
        $nonlocal,             'https://user@staff.example.org',
    );

    plan tests => @supported + @unsupported + 2;

    my $patron = $builder->build_object( { class => 'Koha::Patrons' } );
    foreach my $test (@supported) {
        my ( $base_url, $origin ) = @{$test};
        t::lib::Mocks::mock_preference( 'staffClientBaseURL', $base_url );
        my $authenticator = t::lib::Mocks::Authenticator->new( { origin => $origin } );
        lives_ok { $authenticator->register($patron) } "A browser at $origin with staffClientBaseURL $base_url";
    }

    foreach my $base_url (@unsupported) {
        t::lib::Mocks::mock_preference( 'staffClientBaseURL', $base_url );
        throws_ok { Koha::Auth::WebAuthn->new } qr/Unavailable.*reason => base_url/,
            'Browsers do not support ' . ( $base_url // 'undef' );
    }

    is( Koha::Auth::WebAuthn->unavailable_reason, 'base_url', 'The reason can be explained to the user' );

    t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org' );
    is( Koha::Auth::WebAuthn->unavailable_reason, undef, 'No reason, everything is fine' );

    $schema->storage->txn_rollback;
};

t::lib::Mocks::mock_preference( 'staffClientBaseURL', 'https://staff.example.org' );

subtest 'registration_options() tests' => sub {

    plan tests => 5;

    $schema->storage->txn_begin;

    my $patron =
        $builder->build_object( { class => 'Koha::Patrons', value => { firstname => 'Ada', surname => 'Lovelace' } } );
    my $credential = t::lib::Mocks::Authenticator->new->register($patron);
    t::lib::Mocks::Authenticator->new->register( $builder->build_object( { class => 'Koha::Patrons' } ) );

    my $options = Koha::Auth::WebAuthn->new->registration_options( { patron => $patron, session_id => $SESSION } );

    ok(
        Koha::WebauthnChallenges->redeem( delete $options->{challenge}, $SESSION ),
        'The challenge is for this session'
    );
    is_deeply(
        $options,
        {
            rp   => { id => 'staff.example.org', name => 'staff.example.org' },
            user => { id => encode_base64url( $patron->id ), name => $patron->userid, displayName => 'Ada Lovelace' },
            pubKeyCredParams       => [ { type => 'public-key', alg => -7 }, { type => 'public-key', alg => -257 } ],
            excludeCredentials     => [ $credential->descriptor ],
            authenticatorSelection => { residentKey => 'discouraged', userVerification => 'discouraged' },
            attestation            => 'none',
        },
        'The browser can create a credential for the patron, but not on a key that already has one'
    );

    $options = Koha::Auth::WebAuthn->new->registration_options(
        { patron => $patron, session_id => $SESSION, security_key_only => 1 } );
    is( $options->{authenticatorSelection}->{authenticatorAttachment}, 'cross-platform', 'Not on this computer' );
    is_deeply( $options->{hints}, ['security-key'], 'Suggest a security key' );

    $options = Koha::Auth::WebAuthn->new->registration_options(
        { patron => $patron, session_id => $SESSION, passwordless => 1 } );
    is_deeply(
        $options->{authenticatorSelection},
        { residentKey => 'required', userVerification => 'required' },
        'The key has to know the user if there is no password'
    );

    $schema->storage->txn_rollback;
};

subtest 'verify_registration() tests' => sub {

    plan tests => 14;

    $schema->storage->txn_begin;

    my $patron = $builder->build_object( { class => 'Koha::Patrons' } );

    my $register = sub {
        my ( $authenticator, $changes, $passwordless ) = @_;
        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { patron => $patron, session_id => $SESSION, passwordless => $passwordless };
        my $response = $authenticator->create( $webauthn->registration_options($params), $changes );
        return $webauthn->verify_registration( { %{$params}, response => $response } );
    };

    my $authenticator =
        t::lib::Mocks::Authenticator->new( { sign_count => 7, transports => [ 'usb', 'nfc', 'usb', 'x' ] } );
    my $credential = $register->($authenticator);
    ok( !$credential->in_storage, 'It is up to the caller to store the credential' );
    is_deeply(
        $credential->store->discard_changes->unblessed,
        {
            webauthn_credential_id => $credential->id,
            borrowernumber         => $patron->id,
            credential_id          => decode_base64url( $authenticator->{id} ),
            public_key             => $authenticator->_public_key,
            rp_id                  => 'staff.example.org',
            sign_count             => 7,
            backup_eligible        => 0,
            passwordless           => 0,
            transports             => 'usb,nfc',
            nickname               => undef,
            created_date           => $credential->created_date,
            last_used_date         => undef,
        },
        'Security key'
    );

    $credential = $register->( t::lib::Mocks::Authenticator->new, {}, 1 );
    is( $credential->passwordless, 1, 'The key has a PIN, it can replace the password' );

    $credential = $register->( t::lib::Mocks::Authenticator->new, { user_verified => 0 }, 1 );
    is( $credential->passwordless, 0, 'The key has no PIN, it cannot replace the password' );

    $credential = $register->( t::lib::Mocks::Authenticator->new( { backup_eligible => 1, backed_up => 1 } ) );
    is( $credential->backup_eligible, 1, 'Passkey of a password manager' );

    $authenticator = t::lib::Mocks::Authenticator->new( { algorithm => 'RS256' } );
    is( $register->($authenticator)->public_key, $authenticator->_public_key, 'RSA key' );

    $authenticator = t::lib::Mocks::Authenticator->new( { extensions => { credProtect => 2 } } );
    is( $register->($authenticator)->public_key, $authenticator->_public_key, 'Extensions are ignored' );

    $authenticator = t::lib::Mocks::Authenticator->new( { id => encode_base64url( 'x' x 1023 ) } );
    is( $register->($authenticator)->store->discard_changes->credential_id, 'x' x 1023, 'The longest possible ID' );

    throws_ok { $register->( t::lib::Mocks::Authenticator->new( { id => encode_base64url( 'x' x 1024 ) } ) ) }
    refused('The credential ID is too long'), 'Too long';

    subtest 'A public key has one form only' => sub {
        my $public_key  = t::lib::Mocks::Authenticator->new->_public_key;
        my %public_keys = (
            'Perl object'        => "\xd8\x1a\x82\x63Foo\x01",
            'ES256 as PS256'     => $public_key =~ s/\x26/\x38\x24/r,
            'another curve'      => $public_key =~ s/\x20\x01/\x20\x02/r,
            'one more map entry' => $public_key =~ s/\A\xa5/\xa6/r,
            'shorter coordinate' => substr( $public_key, 0, -1 ),
            'nothing'            => q{},
        );
        plan tests => scalar keys %public_keys;
        foreach my $name ( sort keys %public_keys ) {
            throws_ok { $register->( t::lib::Mocks::Authenticator->new, { public_key => $public_keys{$name} } ) }
            refused('Not an ES256 or RS256 public key'), $name;
        }
    };

    subtest 'What is refused' => sub {
        refused_responses( sub { $register->( t::lib::Mocks::Authenticator->new, @_ ) }, 'webauthn.create' );
    };

    subtest 'Incomplete responses' => sub {
        plan tests => 3;
        throws_ok { Koha::Auth::WebAuthn->new->verify_registration( { response => 'Open Sesame' } ) }
        refused(q{Can't use string}), 'Not a response at all';

        throws_ok { $register->( t::lib::Mocks::Authenticator->new, { flags => 0x05 } ) }
        refused('Trailing bytes in authenticator data'), 'The flags do not announce a credential';

        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { patron => $patron, session_id => $SESSION };
        my $accepted = 0;
        foreach my $length ( 0 .. 163 ) {
            my $response = t::lib::Mocks::Authenticator->new->create( $webauthn->registration_options($params) );
            $response->{response}->{authenticatorData} =
                encode_base64url( substr decode_base64url( $response->{response}->{authenticatorData} ), 0, $length );
            $accepted += eval { $webauthn->verify_registration( { %{$params}, response => $response } ); 1 } // 0;
        }
        is( $accepted, 0, 'Authenticator data cannot be cut anywhere' );
    };

    subtest 'A challenge is for one use in one session' => sub {
        plan tests => 2;
        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { patron => $patron, session_id => $SESSION };
        my $response = t::lib::Mocks::Authenticator->new->create( $webauthn->registration_options($params) );
        throws_ok {
            $webauthn->verify_registration( { %{$params}, response => $response, session_id => 'another' } )
        }
        refused('Not a pending challenge of this session'), 'Another session';
        $webauthn->verify_registration( { %{$params}, response => $response } );
        throws_ok { $webauthn->verify_registration( { %{$params}, response => $response } ) }
        refused('Not a pending challenge of this session'), 'The same response again';
    };

    is( $patron->webauthn_credentials->count, 2, 'Only the stored credentials belong to the patron' );

    $schema->storage->txn_rollback;
};

subtest 'second_factor_options() tests' => sub {

    plan tests => 2;

    $schema->storage->txn_begin;

    my $patron     = $builder->build_object( { class => 'Koha::Patrons' } );
    my $credential = t::lib::Mocks::Authenticator->new->register($patron);
    my $options    = Koha::Auth::WebAuthn->new->second_factor_options(
        { credentials => $patron->webauthn_credentials, session_id => $SESSION } );

    ok(
        Koha::WebauthnChallenges->redeem( delete $options->{challenge}, $SESSION ),
        'The challenge is for this session'
    );
    is_deeply(
        $options,
        {
            rpId             => 'staff.example.org',
            allowCredentials => [ $credential->descriptor ],
            userVerification => 'discouraged',
        },
        'The browser asks for one of the credentials, touching it is enough'
    );

    $schema->storage->txn_rollback;
};

subtest 'verify_second_factor() tests' => sub {

    plan tests => 15;

    $schema->storage->txn_begin;

    my $patron        = $builder->build_object( { class => 'Koha::Patrons' } );
    my $authenticator = t::lib::Mocks::Authenticator->new( { sign_count => 7 } );
    my $credential    = $authenticator->register($patron);

    my $verify = sub {
        my ( $authenticator, $changes ) = @_;
        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { credentials => $patron->webauthn_credentials, session_id => $SESSION };
        my $response = $authenticator->get( $webauthn->second_factor_options($params), $changes );
        return $webauthn->verify_second_factor( { %{$params}, response => $response } );
    };

    is( $verify->($authenticator)->id, $credential->id, 'Returns the credential' );
    $credential->discard_changes;
    is( $credential->sign_count, 8, 'The counter is stored' );
    ok( $credential->last_used_date, 'Koha knows when the credential was used' );

    is( $verify->( $authenticator, { user_verified => 0 } )->id,     $credential->id, 'Touching the key is enough' );
    is( $verify->( $authenticator, { user_handle   => undef } )->id, $credential->id, 'Old keys do not know the user' );
    is( $verify->( $authenticator, { user_handle   => q{} } )->id,   $credential->id, 'The same in some browsers' );

    my $windows_hello     = t::lib::Mocks::Authenticator->new( { algorithm => 'RS256', transports => ['internal'] } );
    my $second_credential = $windows_hello->register($patron);
    is( $verify->($windows_hello)->id, $second_credential->id, 'Another credential of the patron, with an RSA key' );

    throws_ok { $verify->( $authenticator, { sign_count => 9 } ) } refused('Stored signature count'),
        'The counter has to go up';

    throws_ok { $verify->( t::lib::Mocks::Authenticator->new ) } refused('Not one of the accepted credentials'),
        'Unknown key';

    my $another_authenticator = t::lib::Mocks::Authenticator->new;
    $another_authenticator->register( $builder->build_object( { class => 'Koha::Patrons' } ) );
    throws_ok { $verify->($another_authenticator) } refused('Not one of the accepted credentials'),
        'Key of another patron';

    throws_ok { $verify->( $another_authenticator, { id => $authenticator->{id}, user_handle => undef } ) }
    refused('Webauthn signature was not valid'), 'Key of another patron that claims to be the right one';

    subtest 'What is refused' => sub {
        refused_responses(
            sub { $verify->( $windows_hello, @_ ) },
            'webauthn.get',
            'another user' => [ { user_handle => encode_base64url( $patron->id + 1 ) }, 'The credential belongs to' ],
            'a credential that can be copied now' => [ { backup_eligible => 1 }, 'The backup eligibility has changed' ],
            'extensions' => [ { extensions => { x => 1 } }, 'Unexpected length of the authenticator data' ],
        );
    };

    subtest 'Incomplete responses' => sub {
        plan tests => 5;
        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { credentials => $patron->webauthn_credentials, session_id => $SESSION };
        foreach my $part (qw( clientDataJSON authenticatorData signature )) {
            my $response = $windows_hello->get( $webauthn->second_factor_options($params) );
            delete $response->{response}->{$part};
            throws_ok { $webauthn->verify_second_factor( { %{$params}, response => $response } ) }
            refused( $part eq 'signature' ? 'Webauthn signature was not valid' : "There is no $part" ), "No $part";
        }
        my $response = $windows_hello->get( $webauthn->second_factor_options($params) );
        delete $response->{id};
        throws_ok { $webauthn->verify_second_factor( { %{$params}, response => $response } ) }
        refused('There is no id'), 'No credential ID';
        throws_ok { $webauthn->verify_second_factor( { %{$params}, response => {} } ) }
        refused('There is no clientDataJSON'), 'Nothing';
    };

    subtest 'A challenge is for one use in one session' => sub {
        plan tests => 3;
        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { credentials => $patron->webauthn_credentials, session_id => $SESSION };
        my $options  = $webauthn->second_factor_options($params);
        my $response = $authenticator->get($options);
        throws_ok {
            $webauthn->verify_second_factor( { %{$params}, response => $response, session_id => 'another' } )
        }
        refused('Not a pending challenge of this session'), 'Another session';

        my $wrong_response = $authenticator->get( $options, { origin => 'https://evil.example.org' } );
        throws_ok { $webauthn->verify_second_factor( { %{$params}, response => $wrong_response } ) }
        refused('Origin received'), 'A response that is not valid';
        throws_ok { $webauthn->verify_second_factor( { %{$params}, response => $response } ) }
        refused('Not a pending challenge of this session'),
            'The challenge is used, also by a response that is not valid';
    };

    $credential->discard_changes;
    is( $credential->sign_count, 11, 'Nothing is stored for a refused response' );

    $schema->storage->txn_rollback;
};

subtest 'login_options() tests' => sub {

    plan tests => 2;

    $schema->storage->txn_begin;

    my $options = Koha::Auth::WebAuthn->new->login_options( { session_id => $SESSION } );

    ok(
        Koha::WebauthnChallenges->redeem( delete $options->{challenge}, $SESSION ),
        'The challenge is for this session'
    );
    is_deeply(
        $options,
        { rpId => 'staff.example.org', allowCredentials => [], userVerification => 'required' },
        'The browser finds the credentials, touching one is not enough'
    );

    $schema->storage->txn_rollback;
};

subtest 'verify_login() tests' => sub {

    plan tests => 10;

    $schema->storage->txn_begin;

    my $patron        = $builder->build_object( { class => 'Koha::Patrons' } );
    my $authenticator = t::lib::Mocks::Authenticator->new( { sign_count => 7 } );
    my $credential    = $authenticator->register($patron);

    my $colleague                = $builder->build_object( { class => 'Koha::Patrons' } );
    my $colleagues_authenticator = t::lib::Mocks::Authenticator->new;
    $colleagues_authenticator->register($colleague);

    my $verify = sub {
        my ( $authenticator, $changes ) = @_;
        my $webauthn = Koha::Auth::WebAuthn->new;
        my $params   = { credentials => Koha::WebauthnCredentials->search, session_id => $SESSION };
        my $response = $authenticator->get( $webauthn->login_options($params), $changes );
        return $webauthn->verify_login( { %{$params}, response => $response } );
    };

    is( $verify->($authenticator)->borrowernumber, $patron->id, 'The credential tells who the user is' );
    $credential->discard_changes;
    is( $credential->sign_count, 8, 'The counter is stored' );
    ok( $credential->last_used_date, 'Koha knows when the credential was used' );
    is( $verify->($colleagues_authenticator)->borrowernumber, $colleague->id, 'Another user' );

    my $key_without_pin = t::lib::Mocks::Authenticator->new( { user_verified => 0 } );
    $key_without_pin->register($patron);
    throws_ok { $verify->( $key_without_pin, { user_verified => 1 } ) }
    refused('Not one of the accepted credentials'), 'The key had no PIN when it was added';

    my $second_factor = t::lib::Mocks::Authenticator->new;
    $second_factor->register( $patron, { passwordless => 0 } );
    throws_ok { $verify->($second_factor) } refused('Not one of the accepted credentials'),
        'The patron wants to use the key after the password';

    throws_ok { $verify->( t::lib::Mocks::Authenticator->new ) } refused('Not one of the accepted credentials'),
        'Unknown key';

    my $user_handle = encode_base64url( $patron->id );
    throws_ok { $verify->( $colleagues_authenticator, { id => $authenticator->{id}, user_handle => $user_handle } ) }
    refused('Webauthn signature was not valid'), 'Key of another patron that claims to be the right one';

    subtest 'What is refused' => sub {
        refused_responses(
            sub { $verify->( $colleagues_authenticator, @_ ) },
            'webauthn.get',
            'touching the key only' => [ { user_verified => 0 },            'The authenticator has not checked' ],
            'no user'               => [ { user_handle   => undef },        'The authenticator has not checked' ],
            'an empty user'         => [ { user_handle   => q{} },          'The authenticator has not checked' ],
            'another user'          => [ { user_handle   => $user_handle }, 'The credential belongs to another user' ],
        );
    };

    my $webauthn = Koha::Auth::WebAuthn->new;
    my $params   = { credentials => $patron->webauthn_credentials, session_id => $SESSION };
    my $response = $authenticator->get( $webauthn->login_options($params) );
    throws_ok { $webauthn->verify_login( { %{$params}, response => $response, session_id => 'another' } ) }
    refused('Not a pending challenge of this session'), 'Another session';

    $schema->storage->txn_rollback;
};

# Checks that are the same for registration and authentication
sub refused_responses {
    my ( $verify, $type, %more ) = @_;

    my %refused = (
        'another address' => [ { origin => 'https://evil.example.org' },       'Origin received from client data' ],
        'another scheme'  => [ { origin => $http_staff },                      'Origin received from client data' ],
        'another port'    => [ { origin => 'https://staff.example.org:8443' }, 'Origin received from client data' ],
        'another host was signed' => [ { rp_id => 'evil.example.org' }, 'RP ID hash received from authenticator' ],
        'an embedded page (crossOrigin)' =>
            [ { client_data => { crossOrigin => JSON::true } }, 'The page was embedded' ],
        'an embedded page (topOrigin)' =>
            [ { client_data => { topOrigin => 'https://evil.example.org' } }, 'The page was embedded' ],
        'the other ceremony' => [
            { client_data => { type => $type eq 'webauthn.get' ? 'webauthn.create' : 'webauthn.get' } },
            "Type is not $type"
        ],
        'no challenge' => [ { client_data => { challenge => undef } }, 'Not a pending challenge of this' ],
        'a search condition as challenge' =>
            [ { client_data => { challenge => { '!=' => 'x' } } }, 'Not a pending challenge of this session' ],
        'nobody has touched the key'    => [ { user_present => 0 }, 'User not present' ],
        'a backup that is not possible' => [ { backed_up    => 1 }, 'The credential is backed up, but not eligible' ],
        %more,
    );

    plan tests => scalar keys %refused;

    foreach my $name ( sort keys %refused ) {
        my ( $changes, $reason ) = @{ $refused{$name} };
        throws_ok { $verify->($changes) } refused($reason), $name;
    }
}
