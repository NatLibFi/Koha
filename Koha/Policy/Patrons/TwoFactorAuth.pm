package Koha::Policy::Patrons::TwoFactorAuth;

# Copyright 2026 Koha Development Team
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

use C4::Context;

=head1 NAME

Koha::Policy::Patrons::TwoFactorAuth - module to deal with the two-factor authentication policy

=head1 SYNOPSIS

    # The password is correct: is the patron logged in?
    my $auth_state = $patron->two_factor_policy->next_step;

=head1 DESCRIPTION

Tells what is needed from a patron to log in to the staff interface. It only decides,
the second factor itself is checked by L<Koha::Auth::TwoFactorAuth>.

=head1 API

=head2 Class methods

=head3 new

    my $policy = Koha::Policy::Patrons::TwoFactorAuth->new( { patron => $patron } );

=cut

sub new {
    my ( $class, $params ) = @_;
    return bless { patron => $params->{patron} }, $class;
}

=head3 is_enabled

    if ( Koha::Policy::Patrons::TwoFactorAuth->is_enabled ) { ... }

Returns true if two-factor authentication is enabled for at least some staff members.

=cut

sub is_enabled {
    return C4::Context->preference('TwoFactorAuthentication') ne 'disabled';
}

=head2 Instance methods

=head3 requirement

    my $requirement = $policy->requirement;

Returns what is required from the patron: I<disabled>, I<enabled> (it is up to the patron)
or I<enforced>.

=cut

sub requirement {
    my ($self) = @_;
    return C4::Context->preference('TwoFactorAuthentication');
}

=head3 next_step

    my $auth_state = $policy->next_step;

Returns the state of the login once the password has been checked: I<completed>,
I<additional-auth-needed> or I<setup-additional-auth-needed>.

=cut

sub next_step {
    my ($self) = @_;

    my $requirement = $self->requirement;

    return 'completed'              if $requirement eq 'disabled';
    return 'additional-auth-needed' if $self->{patron}->auth_method eq 'two-factor';
    return $requirement eq 'enforced' ? 'setup-additional-auth-needed' : 'completed';
}

1;
