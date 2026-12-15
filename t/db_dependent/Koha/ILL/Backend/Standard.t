#!/usr/bin/perl

# Copyright 2025 Koha Development team
#
# This file is part of Koha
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

use Test::More tests => 3;
use Test::MockModule;
use Test::NoWarnings;

use t::lib::TestBuilder;
use t::lib::Mocks;

use Koha::Database;
use Koha::ILL::Backend::Standard;
use Koha::ILL::Requests;

my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

subtest 'edititem() tests' => sub {

    plan tests => 27;

    $schema->storage->txn_begin;

    # Create a test library for validation
    my $library = $builder->build_object( { class => 'Koha::Libraries' } );

    # Create a test ILL request with NEW status (required for editing)
    my $request = $builder->build_object(
        {
            class => 'Koha::ILL::Requests',
            value => { status => 'NEW', backend => 'Standard' }
        }
    );

    # Add some initial attributes
    $request->add_or_update_attributes(
        {
            title  => 'Original Title',
            author => 'Original Author',
            isbn   => '1234567890'
        }
    );

    my $backend = Koha::ILL::Backend::Standard->new;

    # Test form stage (initial load)
    my $form_params = {
        request => $request,
        other   => { stage => 'init' }
    };

    my $form_result = $backend->edititem($form_params);
    is( $form_result->{error},  0,          'edititem form stage returns success' );
    is( $form_result->{method}, 'edititem', 'edititem form stage returns correct method' );
    is( $form_result->{stage},  'form',     'edititem form stage returns form stage' );

    # Test commit stage (form submission with all required fields)
    my $commit_params = {
        request => $request,
        other   => {
            stage        => 'form',
            type         => 'book',                  # Required field
            branchcode   => $library->branchcode,    # Required field
            title        => 'Updated Title',
            author       => 'Updated Author',
            year         => '2023',                  # New attribute
            custom_key   => "custom1\0custom2",      # Custom fields
            custom_value => "value1\0value2"
        }
    };

    my $commit_result = $backend->edititem($commit_params);

    # Check the result structure (method returns 'create' in commit stage)
    is( $commit_result->{error},  0,        'edititem commit returns success' );
    is( $commit_result->{method}, 'create', 'edititem commit returns create method' );
    is( $commit_result->{stage},  'commit', 'edititem commit returns commit stage' );

    # Refresh request to get updated attributes
    $request->discard_changes;

    # Check attributes were updated correctly
    my $title_attr   = $request->extended_attributes->find( { type => 'title' } );
    my $author_attr  = $request->extended_attributes->find( { type => 'author' } );
    my $year_attr    = $request->extended_attributes->find( { type => 'year' } );
    my $custom1_attr = $request->extended_attributes->find( { type => 'custom1' } );
    my $custom2_attr = $request->extended_attributes->find( { type => 'custom2' } );

    is( $title_attr->value,  'Updated Title',  'Title attribute updated' );
    is( $author_attr->value, 'Updated Author', 'Author attribute updated' );
    ok( $year_attr, 'New year attribute created' );
    is( $year_attr->value,    '2023',   'Year attribute has correct value' );
    is( $custom1_attr->value, 'value1', 'Custom1 attribute created correctly' );
    is( $custom2_attr->value, 'value2', 'Custom2 attribute created correctly' );

    # Remove a custom field and clear a core field
    $backend->edititem(
        {
            request => $request,
            other   => {
                stage               => 'form',
                type                => 'book',
                branchcode          => $library->branchcode,
                title               => 'Updated Title',
                author              => '',
                year                => '2023',
                original_custom_key => "custom1\0custom2",
                custom_key          => 'custom1',
                custom_value        => 'value1'
            }
        }
    );

    ok( !$request->extended_attributes->find( { type => 'custom2' } ), 'Removed custom field is deleted' );
    ok( !$request->extended_attributes->find( { type => 'author' } ),  'Cleared core field is deleted' );

    ok( $request->extended_attributes->find( { type => 'isbn' } ), 'An omitted core field is preserved' );

    # Reopen the form and submit only the remaining custom fields.
    $request->add_or_update_attributes(
        { custom2 => 'value2', custom3 => 'value3', custom4 => 'value4', copyrightclearance_confirmed => 1 } );
    my $edit = $backend->edititem( { request => $request, other => { stage => 'init' } } )->{value}->{other};
    unlike( $edit->{custom_key}, qr/copyrightclearance_confirmed/, 'Workflow data is not a custom field' );
    $request->add_or_update_attributes( { later => 'Added after opening the form' } );

    $edit->{stage} = 'form';
    $edit->{type}  = '';
    delete @{$edit}{qw(custom_key custom_value)};
    $backend->edititem( { request => $request, other => $edit } );
    ok( $request->extended_attributes->find( { type => 'custom1' } ), 'Failed validation does not remove fields' );

    $edit->{type}         = 'book';
    $edit->{custom_key}   = "custom2\0custom3\0renamed";
    $edit->{custom_value} = "0\0\0value4";
    $backend->edititem( { request => $request, other => $edit } );

    my $attrs = $request->extended_attributes;
    ok( !$attrs->find( { type => 'custom1' } ), 'Deleted custom field is removed' );
    is( $attrs->find( { type  => 'custom2' } )->value, '0', 'Zero is a valid value' );
    ok( !$attrs->find( { type => 'custom3' } ), 'Cleared custom field is removed' );
    ok( !$attrs->find( { type => 'custom4' } ), 'Renaming removes the old key' );
    is( $attrs->find( { type  => 'renamed' } )->value, 'value4', 'Renaming preserves the value' );
    ok( $attrs->find( { type  => 'later' } ), 'A field added after opening the form is preserved' );
    ok( $request->get_copyright_clearance_confirmed, 'Workflow attributes are preserved' );

    $edit = $backend->edititem( { request => $request, other => { stage => 'init' } } )->{value}->{other};
    $edit->{stage} = 'form';
    delete @{$edit}{qw(custom_key custom_value)};
    $backend->edititem( { request => $request, other => $edit } );

    ok( !$attrs->find( { type => 'renamed' } ), 'All custom rows can be removed' );
    is( $attrs->find( { type  => 'title' } )->value, 'Updated Title', 'Core metadata is preserved' );
    ok( $request->get_copyright_clearance_confirmed, 'Removing all rows preserves workflow attributes' );

    $schema->storage->txn_rollback;
};

subtest 'metadata() tests' => sub {

    plan tests => 9;

    $schema->storage->txn_begin;

    # Create a test ILL request
    my $request = $builder->build_object( { class => 'Koha::ILL::Requests' } );

    # Add various attributes including some that should be ignored
    $request->add_or_update_attributes(
        {
            title        => 'Test Title',
            author       => 'Test Author',
            isbn         => '1234567890',
            eissn        => 'eissntest',
            year         => '2023',
            custom_field => 'custom_value',

            # These should be ignored by metadata()
            requested_partners           => 'partner@example.com',
            type                         => 'book',
            copyrightclearance_confirmed => '1',
            unauthenticated_email        => 'user@example.com'
        }
    );

    my $backend  = Koha::ILL::Backend::Standard->new;
    my $metadata = $backend->metadata($request);

    # Check that metadata is a hashref
    is( ref($metadata), 'HASH', 'metadata returns a hashref' );

    # Check that included attributes are present (metadata uses display names)
    is( $metadata->{Title},        'Test Title',   'Title included in metadata' );
    is( $metadata->{Author},       'Test Author',  'Author included in metadata' );
    is( $metadata->{ISBN},         '1234567890',   'ISBN included in metadata' );
    is( $metadata->{eISSN},        'eissntest',    'eISSN included in metadata' );
    is( $metadata->{Year},         '2023',         'Year included in metadata' );
    is( $metadata->{Custom_field}, 'custom_value', 'Custom field included in metadata' );

    # Check that ignored attributes are excluded
    ok( !exists $metadata->{Requested_partners},           'requested_partners excluded from metadata' );
    ok( !exists $metadata->{Copyrightclearance_confirmed}, 'copyrightclearance_confirmed excluded from metadata' );

    $schema->storage->txn_rollback;
};
