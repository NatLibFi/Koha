use Modern::Perl;
use Koha::Installer::Output qw(say_warning say_success say_info);

return {
    bug_number  => "44005",
    description => "Add TwoFactorAuthenticationEmailFallback system preference",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        # Existing behaviour is to offer the email fallback, so default to enabled
        $dbh->do(
            q{
            INSERT IGNORE INTO systempreferences (variable, value, options, explanation, type)
            VALUES ('TwoFactorAuthenticationEmailFallback', '1', NULL, NULL, 'YesNo')
        }
        );

        say $out "Added new system preference 'TwoFactorAuthenticationEmailFallback'";
    },
};
