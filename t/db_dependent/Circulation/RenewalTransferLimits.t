#!/usr/bin/perl

# Copyright 2026 National Library of Finland
#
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

use Test::More tests => 3;

use C4::Circulation qw( AddIssue CanBookBeRenewed );
use C4::Reserves    qw( AddReserve CanItemBeReserved CheckReserves );
use Koha::CirculationRules;
use Koha::Database;
use Koha::Item::Transfer::Limit;
use t::lib::Mocks;
use t::lib::TestBuilder;

my $schema  = Koha::Database->schema;
my $builder = t::lib::TestBuilder->new;

for my $policy ( [ 'itemtype', 1 ], [ 'itemtype', 0 ], [ 'ccode', 1 ] ) {
    my ( $limit_type, $item_level_itypes ) = @$policy;
    subtest "$limit_type limits, item-level_itypes=$item_level_itypes" => sub {
        plan tests => 17;
        $schema->storage->txn_begin;

        my $pickup = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
        my $source = $builder->build_object( { class => 'Koha::Libraries', value => { pickup_location => 1 } } );
        my $borrower =
            $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $pickup->branchcode } } );
        my $holder =
            $builder->build_object( { class => 'Koha::Patrons', value => { branchcode => $source->branchcode } } );

        # The hold pickup differs from the holder's home library.
        t::lib::Mocks::mock_userenv( { patron => $borrower, branchcode => $pickup->branchcode } );
        my %preferences = (
            AllowRenewalIfOtherItemsAvailable => 1,
            BranchTransferLimitsType          => $limit_type,
            UseBranchTransferLimits           => 1,
            'item-level_itypes'               => $item_level_itypes,
            RecordStaffUserOnCheckout         => 0,
            IndependentBranches               => 0,
            UseRecalls                        => 0,
            RestrictionBlockRenewing          => 0,
            OverduesBlockRenewing             => 'allow',
            FineNoRenewals                    => 999999,
        );
        t::lib::Mocks::mock_preference( $_, $preferences{$_} ) for keys %preferences;
        Koha::CirculationRules->search->delete;

        my $title = $builder->build_sample_biblio;
        my $borrowed =
            $builder->build_sample_item( { biblionumber => $title->biblionumber, library => $pickup->branchcode } );
        my $type      = $borrowed->effective_itemtype;
        my $alternate = $builder->build_sample_item(
            { biblionumber => $title->biblionumber, library => $source->branchcode, itype => $type } );

        # Transfer limits follow the current location, not the owning library.
        $alternate->homebranch( $pickup->branchcode )->store;
        my $ccode = $builder->build_object( { class => 'Koha::AuthorisedValues', value => { category => 'CCODE' } } )
            ->authorised_value;
        $_->ccode($ccode)->store for ( $borrowed, $alternate );
        Koha::CirculationRules->set_rules(
            {
                categorycode => undef, itemtype => undef, branchcode => undef,
                rules        => {
                    reservesallowed => 25,    holds_per_record => 25,     onshelfholds    => 1,
                    issuelength     => 14,    lengthunit       => 'days', renewalsallowed => 1, renewalperiod => 7,
                    norenewalbefore => undef, auto_renew       => 0,      maxissueqty     => 20,
                },
            }
        );
        my $issue = AddIssue( $borrower, $borrowed->barcode );
        ok( $issue, 'Fixture checkout created' ) or BAIL_OUT('Cannot create checkout');
        my ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is( $can_renew, 1, 'No hold: renewal allowed' );

        my $hold = AddReserve(
            {
                branchcode   => $pickup->branchcode,  borrowernumber => $holder->borrowernumber,
                biblionumber => $title->biblionumber, priority       => 1,
            }
        );
        ok( $hold, 'Competing title-level hold created' ) or BAIL_OUT('Cannot create hold');
        my ( undef, undef, $holds ) = CheckReserves( $borrowed->get_from_storage );
        is( scalar @$holds, 1, 'Checkout can fill one competing hold' );
        ok( $borrowed->can_be_transferred( { to => $pickup } ),  'Borrowed copy can reach pickup' );
        ok( $alternate->can_be_transferred( { to => $pickup } ), 'Alternate can initially reach pickup' );
        ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is( $can_renew, 1, 'Transferable alternate: renewal allowed' );

        my $limit = Koha::Item::Transfer::Limit->new(
            {
                fromBranch  => $source->branchcode, toBranch => $pickup->branchcode,
                $limit_type => $limit_type eq 'ccode' ? $ccode : $type
            }
        )->store;
        ok( !$alternate->can_be_transferred( { to => $pickup } ), 'Real transfer limit blocks alternate' );
        is(
            CanItemBeReserved( $holder, $alternate, $pickup->branchcode, { ignore_hold_counts => 1 } )->{status},
            'cannotBeTransferred', 'Pickup-aware eligibility rejects alternate'
        );
        ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is_deeply( [ $can_renew, $reason ], [ 0, 'on_reserve' ], 'Unreachable alternate: renewal denied' );

        my $local_alternate = $builder->build_sample_item(
            { biblionumber => $title->biblionumber, library => $pickup->branchcode, itype => $type } );
        ok( $local_alternate->can_be_transferred( { to => $pickup } ), 'A second alternate can reach pickup' );
        ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is( $can_renew, 1, 'One reachable alternate suffices despite another blocked copy' );
        $local_alternate->delete;
        ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is_deeply( [ $can_renew, $reason ], [ 0, 'on_reserve' ], 'Removing the reachable copy blocks renewal again' );

        t::lib::Mocks::mock_preference( 'UseBranchTransferLimits', 0 );
        ok( $alternate->can_be_transferred( { to => $pickup } ), 'Disabling limits makes alternate transferable' );
        ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is( $can_renew, 1, 'Limits disabled: renewal allowed' );

        t::lib::Mocks::mock_preference( 'UseBranchTransferLimits', 1 );
        $limit->delete;
        ok( $alternate->can_be_transferred( { to => $pickup } ), 'Removing limit makes alternate transferable' );
        ( $can_renew, $reason ) = CanBookBeRenewed( $borrower, $issue );
        is( $can_renew, 1, 'Limit removed: renewal allowed' );

        $schema->storage->txn_rollback;
    };
}
