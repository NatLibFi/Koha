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

use Test::More;
use Test::NoWarnings;
use Test::WWW::Mechanize;
use HTML::TreeBuilder;

use C4::Context;

my $staff_url = $ENV{KOHA_INTRANET_URL};
my $opac_url  = $ENV{KOHA_OPAC_URL};
plan skip_all => 'Set KOHA_INTRANET_URL and KOHA_OPAC_URL to run these tests'
    unless $staff_url && $opac_url;
plan skip_all => 'These content types apply to MARC21'
    unless C4::Context->preference('marcflavour') eq 'MARC21';

plan tests => 7;

$staff_url =~ s{/$}{};
$opac_url  =~ s{/$}{};

my $staff = Test::WWW::Mechanize->new;
$staff->get_ok( "$staff_url/cgi-bin/koha/mainpage.pl", 'Open staff login' );
$staff->submit_form_ok(
    {
        form_name => 'loginform',
        fields    => {
            login_userid   => $ENV{KOHA_USER} || 'koha',
            login_password => $ENV{KOHA_PASS} || 'koha',
        },
    },
    'Log in to the staff interface'
);

$staff->get_ok( "$staff_url/cgi-bin/koha/catalogue/search.pl?expanded_options=1", 'Open expanded staff search' );
my $opac = Test::WWW::Mechanize->new;
$opac->get_ok( "$opac_url/cgi-bin/koha/opac-search.pl?expanded_options=1", 'Open expanded OPAC search' );

# MARC21 Books 008/24-27 searchable nature-of-contents codes.
my @expected = map { "ctype:$_" } split //, '256abcdefgijklmnopqrstuvwyz';

is_deeply( content_type_values( $staff->content ), \@expected, 'Staff search offers all MARC21 content types' );
is_deeply( content_type_values( $opac->content ),  \@expected, 'OPAC search offers all MARC21 content types' );

sub content_type_values {
    my ($html) = @_;
    my $tree   = HTML::TreeBuilder->new_from_content($html);
    my @values = sort grep { /^ctype:/ }
        map { $_->attr('value') // '' } $tree->look_down( _tag => 'option' );
    $tree->delete;
    return \@values;
}
