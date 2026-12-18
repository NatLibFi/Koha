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

use Test::NoWarnings;
use Test::More tests => 3;

use Koha::WebauthnCredential;

subtest 'descriptor() tests' => sub {

    plan tests => 2;

    my $credential = Koha::WebauthnCredential->new( { credential_id => "\x00\xff\xfe", transports => 'nfc,usb' } );
    is_deeply( $credential->descriptor, { type => 'public-key', id => 'AP_-', transports => [ 'nfc', 'usb' ] } );

    $credential->transports(undef);
    is_deeply( $credential->descriptor, { type => 'public-key', id => 'AP_-', transports => [] } );
};

subtest 'method() tests' => sub {

    my @tests = (
        [ 'usb',             0, 'security_key', 'Security key' ],
        [ 'nfc,usb',         0, 'security_key', 'Security key with NFC' ],
        [ 'smart-card',      0, 'security_key', 'Smart card' ],
        [ 'usb',             1, 'passkey',      'It can be copied' ],
        [ 'internal',        0, 'passkey',      'Part of the computer' ],
        [ 'hybrid,internal', 1, 'passkey',      'Phone or password manager' ],
        [ 'hybrid,usb',      0, 'passkey',      'Not only connected from outside' ],
        [ 'telepathy',       0, 'passkey',      'Unknown' ],
        [ q{},               0, 'passkey',      'The browser did not tell' ],
        [ undef,             0, 'passkey',      'Nothing is known' ],
    );

    plan tests => scalar @tests;

    foreach my $test (@tests) {
        my ( $transports, $backup_eligible, $method, $name ) = @{$test};
        my $credential =
            Koha::WebauthnCredential->new( { transports => $transports, backup_eligible => $backup_eligible } );
        is( $credential->method, $method, $name );
    }
};
