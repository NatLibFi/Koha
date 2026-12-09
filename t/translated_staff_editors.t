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

use Modern::Perl;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin    qw($Bin);
use Template;
use Test::More tests => 4;
use Test::NoWarnings;

my $root     = File::Spec->rel2abs("$Bin/..");
my $output   = tempdir( CLEANUP => 1 );
my $po       = "$output/uk-UA-staff-prog.po";
my $source   = "$root/koha-tmpl/intranet-tmpl/prog/en";
my $renderer = Template->new;

open my $catalog, '>:encoding(UTF-8)', $po or die "Cannot write $po: $!";
print {$catalog} <<'PO';
msgid ""
msgstr ""
"Language: uk-UA\n"
"Content-Type: text/plain; charset=UTF-8\n"
PO
close $catalog or die "Cannot close $po: $!";

my @templates = qw(cataloguing/addbiblio.tt authorities/authorities.tt);
my $status    = system(
    $^X,       "-I$root",      "$root/misc/translator/tmpl_process3.pl",
    'install', '-q',           '-i', "$source/", '-o', $output, '-s', $po, '-r',
    '-f',      'addbiblio.tt', '-f', 'authorities.tt',
);
is( $status, 0, 'Generated both Ukrainian staff templates' ) or BAIL_OUT('Template generation failed');

for my $template (@templates) {
    subtest $template => sub {
        my $file = "$output/modules/$template";
        open my $translated, '<:encoding(UTF-8)', $file or die "Cannot read $file: $!";
        my $contents = do { local $/; <$translated> };
        close $translated;

        my ($assignment) = $contents =~ /^\s*(var auth_values_creation = [^;]*;)/m;
        ok( $assignment, 'Found the generated JavaScript assignment' ) or return;

        for my $enabled ( 0, 1 ) {
            for my $permitted ( 0, 1 ) {
                my $rendered = '';
                my $expected = $enabled && $permitted ? 1 : 0;
                my $label    = "preference=$enabled, permission=$permitted";
                my $ok       = $renderer->process(
                    \$assignment,
                    {
                        Koha                                   => { Preference => sub { return $enabled } },
                        CAN_user_parameters_manage_auth_values => $permitted,
                    },
                    \$rendered,
                );
                ok( $ok, "Rendered $label" ) or diag $renderer->error;
                is( $rendered, "var auth_values_creation = $expected;", "Preserved JavaScript value with $label" );
            }
        }
    };
}
