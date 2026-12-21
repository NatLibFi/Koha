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

use FindBin;
use Test::More tests => 4;
use Test::MockModule qw(strict);
use Test::NoWarnings;

use t::lib::Mocks;
use t::lib::TestBuilder;
use Koha::AuthorisedValueCategories;
use Koha::Database;
use Koha::Report;

my $schema = Koha::Database->new->schema;
$schema->storage->txn_begin;

my $builder = t::lib::TestBuilder->new;
my $staff   = $builder->build_object( { class => 'Koha::Patrons', value => { flags => 1 } } );
t::lib::Mocks::mock_preference( 'ReportsRunInBackground', 'never' );
t::lib::Mocks::mock_preference( 'LimitReportsBy',         'none' );

Koha::AuthorisedValueCategories->find_or_create( { category_name => 'CATEGORY' } );
my $value  = $builder->build_object( { class => 'Koha::AuthorisedValues', value => { category => 'CATEGORY' } } );
my $report = Koha::Report->new(
    {
        report_name => 'Runtime parameters',
        savedsql => q{SELECT <<One|CATEGORY>>, <<All|CATEGORY:all>>, <<Many|CATEGORY:in>>, <<One|CATEGORY>>, <<Text>>},
    }
)->store;

# Exercise the saved report CGI up to the point where it hands the form to the template.
my $template = bless {}, 'C4::Templates';
my $auth     = Test::MockModule->new('C4::Auth');
$auth->redefine( get_template_and_user => sub { return ( $template, $staff->borrowernumber, undef ) } );
my $templates = Test::MockModule->new('C4::Templates');
$templates->redefine( output => sub { return '' } );
my $output = Test::MockModule->new('C4::Output');
$output->redefine( output_html_with_http_headers => sub { } );

local $ENV{REQUEST_METHOD} = 'GET';
local $ENV{QUERY_STRING}   = 'op=run&id=' . $report->id;
do "$FindBin::Bin/../../../reports/guided_reports.pl";
die $@ if $@;

my $params = $template->{VARS}->{sql_params};
is_deeply(
    [ map { [ @{$_}{qw(name include_all select_multiple)} ] } @$params ],
    [
        [ 'One|CATEGORY',     undef, undef ],
        [ 'All|CATEGORY:all', 'all', undef ],
        [ 'Many|CATEGORY:in', undef, 'multiple' ],
        [ 'Text',             undef, undef ],
    ],
    'Only explicit options enable the All choice or multiple selection'
);
ok(
    ( grep { $_ eq $value->authorised_value } @{ $params->[0]->{input}->{values} } ),
    'The single select offers the authorised value'
);
is( $params->[3]->{input}, 'text', 'A parameter without a type uses a text box' );

$schema->storage->txn_rollback;
