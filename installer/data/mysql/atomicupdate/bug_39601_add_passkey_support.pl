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
use Koha::Installer::Output qw(say_warning say_success say_info);

return {
    bug_number  => "39601",
    description => "Add passkey support to Koha as an authentication mechanism",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        # Create webauthn_credentials table
        if ( !TableExists('webauthn_credentials') ) {
            $dbh->do(
                q{
                CREATE TABLE `webauthn_credentials` (
                    `webauthn_credential_id` int(11) NOT NULL AUTO_INCREMENT COMMENT 'primary key',
                    `borrowernumber` int(11) NOT NULL COMMENT 'foreign key to borrowers.borrowernumber',
                    `credential_id` varbinary(1024) NOT NULL COMMENT 'WebAuthn credential identifier',
                    `public_key` varbinary(1024) NOT NULL COMMENT 'COSE public key for the credential',
                    `rp_id` varchar(255) NOT NULL COMMENT 'host name of the staff interface the credential was created for',
                    `sign_count` int(10) unsigned NOT NULL DEFAULT 0 COMMENT 'signature counter for replay detection',
                    `backup_eligible` tinyint(1) NOT NULL COMMENT 'can the credential be copied to other devices',
                    `passwordless` tinyint(1) NOT NULL DEFAULT 0 COMMENT 'can the credential be used to log in without a password',
                    `transports` varchar(255) DEFAULT NULL COMMENT 'comma-separated list of authenticator transports',
                    `nickname` varchar(255) DEFAULT NULL COMMENT 'user-assigned name for the credential',
                    `created_date` timestamp NOT NULL DEFAULT current_timestamp() COMMENT 'date and time the credential was registered',
                    `last_used_date` datetime DEFAULT NULL COMMENT 'date and time the credential was last used to authenticate',
                    PRIMARY KEY (`webauthn_credential_id`),
                    UNIQUE KEY `credential_id` (`credential_id`),
                    KEY `fk_webauthn_credentials_borrowernumber` (`borrowernumber`),
                    CONSTRAINT `fk_webauthn_credentials_borrowernumber` FOREIGN KEY (`borrowernumber`)
                        REFERENCES `borrowers` (`borrowernumber`) ON DELETE CASCADE ON UPDATE CASCADE
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
            }
            );
            say_success( $out, "Created table 'webauthn_credentials'" );
        } else {
            say_info( $out, "Table 'webauthn_credentials' already exists!" );
        }

        # Create webauthn_challenges table
        if ( !TableExists('webauthn_challenges') ) {
            $dbh->do(
                q{
                CREATE TABLE `webauthn_challenges` (
                    `challenge` varchar(43) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL COMMENT 'random value the authenticator has to sign',
                    `session_id` varchar(32) NOT NULL COMMENT 'session the challenge was created for',
                    `expires` int(10) unsigned NOT NULL COMMENT 'expiration time in seconds',
                    PRIMARY KEY (`challenge`),
                    KEY `expires` (`expires`)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
            }
            );
            say_success( $out, "Created table 'webauthn_challenges'" );
        } else {
            say_info( $out, "Table 'webauthn_challenges' already exists!" );
        }
    },
};
