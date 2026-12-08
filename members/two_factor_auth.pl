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

use CGI qw(-utf8);

use C4::Auth   qw( get_session get_template_and_user );
use C4::Log    qw( logaction );
use C4::Output qw( output_and_exit output_html_with_http_headers );

use Koha::Patrons;
use Koha::Auth::TwoFactorAuth;
use Koha::Auth::WebAuthn;
use Koha::Policy::Patrons::TwoFactorAuth;

my $cgi = CGI->new;

my ( $template, $loggedinuser, $cookie ) = get_template_and_user(
    {
        template_name => 'members/two_factor_auth.tt',
        query         => $cgi,
        type          => 'intranet',
        flagsrequired => { catalogue => 1 },
    }
);

my $op        = $cgi->param('op')             // '';
my $patron_id = $cgi->param('borrowernumber') // '';

my $another_user = $patron_id && $patron_id ne $loggedinuser;

my $logged_in_user = Koha::Patrons->find($loggedinuser);

if ( $another_user && !$logged_in_user->is_superlibrarian() ) {
    print $cgi->redirect("/cgi-bin/koha/errors/403.pl");
    exit;
}

my $patron =
    $another_user
    ? Koha::Patrons->find($patron_id)
    : $logged_in_user;

if ( !$patron || $patron->two_factor_policy->requirement eq 'disabled' ) {
    print $cgi->redirect("/cgi-bin/koha/errors/404.pl");
    exit;
}

# An unattended computer must not be enough to change how its user logs in
my $session    = get_session( C4::Context->userenv->{session_id} );
my $can_change = !$another_user && Koha::Policy::Patrons::TwoFactorAuth->is_recent_login($session);

if ( $op eq 'cud-disable-2FA' && ( $another_user || ( $can_change && $patron->two_factor_policy->can_disable ) ) ) {

    $patron->reset_2fa();

    if ( $patron->notice_email_address ) {
        $patron->queue_notice(
            {
                letter_params => {
                    module      => 'members',
                    letter_code => '2FA_DISABLE',
                    branchcode  => $patron->branchcode,
                    lang        => $patron->lang,
                    tables      => {
                        branches  => $patron->branchcode,
                        borrowers => $patron->id
                    },
                },
                message_transports => ['email'],
            }
        );
    }
} elsif ( $op eq 'cud-remove-key' && $can_change ) {

    my $credential = $patron->webauthn_credentials->find( scalar $cgi->param('webauthn_credential_id') );
    if ( $credential && $patron->two_factor_policy->can_remove($credential) ) {
        $credential->delete;
        logaction( 'MEMBERS', 'REMOVE 2FA KEY', $patron->id, $credential->nickname )
            if C4::Context->preference('BorrowersLog');
    }
} elsif ( $op eq 'cud-remove-codes' && $can_change ) {

    $patron->secret(undef)->store if $patron->two_factor_policy->can_remove_codes;
}

$template->param(
    another_user                => $another_user,
    can_change                  => $can_change,
    credentials                 => $patron->webauthn_credentials,
    missing_key                 => !C4::Context->config('encryption_key'),
    op                          => $op,
    patron                      => $patron,
    policy                      => $patron->two_factor_policy( { used_method => $session->param('2FA-method') } ),
    webauthn_unavailable_reason => Koha::Auth::WebAuthn->unavailable_reason,
);

output_html_with_http_headers $cgi, $cookie, $template->output;
