use Modern::Perl;
use Koha::Installer::Output qw(say_success say_info);

return {
    bug_number  => "41928",
    description => "Set the lifetime of two-factor authentication codes sent by email",
    up          => sub {
        my ($args) = @_;
        my ( $dbh, $out ) = @$args{qw(dbh out)};

        $dbh->do(
            q{
            INSERT IGNORE INTO systempreferences (variable, value)
            VALUES ('TwoFactorAuthenticationEmailCodeValidity', '1')
        }
        );
        say_success( $out, "Added TwoFactorAuthenticationEmailCodeValidity" );

        # Only update the original English notice, including the older version with a trailing space.
        my $greeting = 'Dear [% borrower.firstname %] [% borrower.surname %] ([% borrower.cardnumber %])';
        my $token    = 'Your authentication token is [% otp_token %].';
        my $expiry =
            'Use the most recent code. It expires [% IF otp_minutes == 1 %]one minute[% ELSE %][% otp_minutes %] minutes[% END %] after Koha generates it.';
        $dbh->do(
            q{
            UPDATE letter SET content = REPLACE(content, 'It is valid one minute.', ?)
            WHERE module = 'members' AND code = '2FA_OTP_TOKEN' AND message_transport_type = 'email'
              AND lang = 'default' AND branchcode = '' AND BINARY content IN (?, ?)
        }, undef, $expiry,
            map { "$greeting\r\n\r\n$token$_\r\nIt is valid one minute." } ( '', ' ' )
        );
        say_info( $out, "Check custom 2FA_OTP_TOKEN notices. Use [% otp_minutes %] for the validity in minutes." );
    },
};
