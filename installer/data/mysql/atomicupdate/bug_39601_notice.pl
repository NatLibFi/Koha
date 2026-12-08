use Modern::Perl;
use Koha::Installer::Output qw(say_success);

return {
    bug_number  => "39601",
    description => "Add the 2FA_ADD_KEY notice",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        $dbh->do(
            q{
            INSERT IGNORE INTO letter (module, code, branchcode, name, is_html, title, content, message_transport_type, lang)
            VALUES ('members', '2FA_ADD_KEY', '', 'Confirmation of adding a passkey or security key', 1, 'Confirmation of adding a passkey or security key', '<p>Dear [% borrower.firstname %] [% borrower.surname %],</p>\r\n<p>This is to confirm that someone added a passkey or security key to your account.</p>\r\n<p>If you did not do this, someone else may be using your account. Please contact technical support.</p>\r\n<p>Your library</p>', 'email', 'default')
        }
        );

        say_success( $out, "Added the notice '2FA_ADD_KEY'" );
    },
};
