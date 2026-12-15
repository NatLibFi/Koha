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
use LWP::UserAgent;
use MARC::Field;
use MARC::Record;
use Mojo::DOM;
use URI;

use C4::Biblio qw( AddBiblio );
use C4::Context;
use Koha::Database;
use Koha::SearchEngine::Elasticsearch::Indexer;

my $opac_url = $ENV{KOHA_OPAC_URL};
plan skip_all => 'KOHA_OPAC_URL is required' unless $opac_url;
plan skip_all => 'This test requires a MARC21 Elasticsearch catalogue'
    unless C4::Context->preference('marcflavour') eq 'MARC21'
    && C4::Context->preference('SearchEngine') eq 'Elasticsearch';

plan tests => 6;

my $ua     = LWP::UserAgent->new( timeout => 10 );
my $search = URI->new_abs( '/cgi-bin/koha/opac-search.pl', $opac_url );
my $form   = $search->clone;
$form->query_form( expanded_options => 1 );
my $format = fetch_page($form)->find('#subtype_format option')->first( sub { $_->text eq 'Braille' } );
ok( $format && length $format->attr('value'), 'The search form offers a Braille limit' )
    or BAIL_OUT('Enable the subtype option in OpacAdvSearchMoreOptions');

my $schema        = Koha::Database->schema;
my $indexer       = Koha::SearchEngine::Elasticsearch::Indexer->new( { index => 'biblios' } );
my $search_engine = $indexer->get_elasticsearch;
my $group         = 'braillefixture' . time . $$;
my ( @ids, @indexed );

for my $fixture ( [ tc => 'shared' ], [ fb => 'other' ], [ ta => 'shared' ] ) {
    my ( $code, $keyword ) = @$fixture;
    my $record = MARC::Record->new;
    $record->append_fields(
        MARC::Field->new( '007', $code ),
        MARC::Field->new( '245', '0', '0', a => "$group $keyword $code" ),
    );
    my ($id) = AddBiblio( $record, '', { skip_record_index => 1 } );
    BAIL_OUT('Could not create the search fixture') unless $id;
    push @ids, $id;
}

my $updated = $indexer->update_index( \@ids );
@indexed = map { $_->{index}{_id} } grep { !$_->{index}{error} } @{ $updated->{items} };
BAIL_OUT('Could not index every search fixture') if $updated->{errors} || @indexed != @ids;
$search_engine->indices->refresh( index => $indexer->index_name );

my ( $text_braille, $tactile_braille, $print ) = @ids;
my $braille = $format->attr('value');

is_deeply( hits($group),          \@ids,                     'The fixture query finds all three formats' );
is_deeply( hits("$group shared"), [ $text_braille, $print ], 'The shared keyword finds Braille and regular print' );
is_deeply(
    hits( $group, $braille ), [ $text_braille, $tactile_braille ],
    'Braille finds both MARC21 codes and excludes print'
);
is_deeply( hits( "$group shared", $braille ), [$text_braille], 'Braille and a keyword must both match' );

sub fetch_page {
    my ($url) = @_;
    my $response = $ua->get($url);
    BAIL_OUT( sprintf 'OPAC request failed: %s', $response->status_line ) unless $response->is_success;
    return Mojo::DOM->new( $response->decoded_content );
}

sub hits {
    my ( $query, $limit ) = @_;
    $search->query_form( idx => 'kw', q => $query, ( defined $limit ? ( limit => $limit ) : () ) );
    my $page = fetch_page($search);

    my $detail = $page->at('#catalogue_detail_biblio[data-biblionumber]');
    return [ 0 + $detail->attr('data-biblionumber') ] if $detail;

    my @hits = map { 0 + substr( $_->attr('id'), length 'title_summary_' ) } $page->find('.title_summary[id]')->each;
    return [ sort { $a <=> $b } @hits ];
}

END {
    local $?;
    if (@indexed) {
        eval {
            $indexer->delete_index( \@indexed );
            $search_engine->indices->refresh( index => $indexer->index_name );
            1;
        }
            or warn "Could not remove indexed test records: $@";
    }
    $schema->resultset('Biblio')->search( { biblionumber => { -in => \@ids } } )->delete if @ids;
}
