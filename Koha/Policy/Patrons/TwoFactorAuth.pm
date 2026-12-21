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

use List::Util qw( any first );

use C4::Context;
use Koha::Auth::WebAuthn;

# How long after the login users can change how they log in, in seconds
use constant MAX_SESSION_AGE => 15 * 60;

# What can be required to log in, from the most lenient to the strictest
my @REQUIREMENTS = qw( disabled enabled enforced enforced_passkey enforced_security_key );

my %STRENGTH = ( otp => 1, passkey => 2, security_key => 3 );

# Any second factor is enough for all other requirements
my %MINIMUM_STRENGTH = ( enforced_passkey => $STRENGTH{passkey}, enforced_security_key => $STRENGTH{security_key} );

=head1 NAME

Koha::Policy::Patrons::TwoFactorAuth - module to deal with the two-factor authentication policy

=head1 SYNOPSIS

    # The password is correct: is the patron logged in?
    my $auth_state = $patron->two_factor_policy->next_step;

    # If not, what can be used for the second step?
    my $is_code_accepted = $patron->two_factor_policy->accepts_code;
    my $credentials      = $patron->two_factor_policy->accepted_credentials;

    # The patron is logged in: can they add another security key?
    my $policy = $patron->two_factor_policy( { used_method => $session->param('2FA-method') } );
    if ( $policy->can_add('security_key') ) { ... }

=head1 DESCRIPTION

Tells what is needed from a patron to log in to the staff interface. It only decides, the second
factor itself is checked by L<Koha::Auth::TwoFactorAuth> and L<Koha::Auth::WebAuthn>.

=head1 API

=head2 Class methods

=head3 new

    my $policy = Koha::Policy::Patrons::TwoFactorAuth->new(
        { patron => $patron, [ used_method => $method ] } );

The methods are I<otp> for a code, I<passkey> and I<security_key>, see L<Koha::WebauthnCredential>.
I<used_method> is the one that was used in the current login. What the patron owns or has just added
does not count.

=cut

sub new {
    my ( $class, $params ) = @_;
    return bless { patron => $params->{patron}, used_method => $params->{used_method} }, $class;
}

=head3 is_enabled

    if ( Koha::Policy::Patrons::TwoFactorAuth->is_enabled ) { ... }

Returns true if two-factor authentication is enabled for at least some staff members.

=cut

sub is_enabled {
    return C4::Context->preference('TwoFactorAuthentication') ne 'disabled'
        || C4::Context->preference('TwoFactorAuthenticationAsSuperlibrarian') ne 'inherit';
}

=head3 is_passkey_login_available

    if ( Koha::Policy::Patrons::TwoFactorAuth->is_passkey_login_available ) { ... }

Returns true if a passkey or security key can be used instead of the username and password.
L</can_replace_password> tells if this is allowed for a certain patron.

=cut

sub is_passkey_login_available {
    my ($class) = @_;

    return
           C4::Context->preference('TwoFactorAuthenticationPasswordless')
        && $class->is_enabled
        && !Koha::Auth::WebAuthn->unavailable_reason ? 1 : 0;
}

=head3 is_recent_login

    if ( Koha::Policy::Patrons::TwoFactorAuth->is_recent_login($session) ) { ... }

Returns true if the user has just logged in. This is needed before they change how they log in: it must
not be possible for somebody who finds an unattended computer.

=cut

sub is_recent_login {
    my ( $class, $session ) = @_;

    return $session && $session->ctime > time - MAX_SESSION_AGE ? 1 : 0;
}

=head2 Instance methods

=head3 requirement

    my $requirement = $policy->requirement;

Returns what is required from the patron: I<disabled>, I<enabled> (it is up to the patron),
I<enforced>, I<enforced_passkey> (a passkey or a security key) or I<enforced_security_key>.
For a superlibrarian it is the stricter of the two system preferences.

=cut

sub requirement {
    my ($self) = @_;

    my %preferences = ( C4::Context->preference('TwoFactorAuthentication') => 1 );
    $preferences{ C4::Context->preference('TwoFactorAuthenticationAsSuperlibrarian') } = 1
        if $self->{patron}->is_superlibrarian;

    return ( first { $preferences{$_} } reverse @REQUIREMENTS ) // 'enabled';
}

=head3 is_met_by

    if ( $policy->is_met_by($method) ) { ... }

Returns true if a login with this second factor is complete.

=cut

sub is_met_by {
    my ( $self, $method ) = @_;

    return ( $STRENGTH{$method} // 0 ) >= ( $MINIMUM_STRENGTH{ $self->requirement } // 1 ) ? 1 : 0;
}

=head3 can_replace_password

    if ( $policy->can_replace_password($method) ) { ... }

Returns true if the patron can log in with this method alone. It has to meet the requirement, there is
no second step that could ask for more.

=cut

sub can_replace_password {
    my ( $self, $method ) = @_;

    return
           $self->is_passkey_login_available
        && $method ne 'otp'
        && $self->requirement ne 'disabled'
        && $self->is_met_by($method) ? 1 : 0;
}

=head3 next_step

    my $auth_state = $policy->next_step;

Returns the state of the login once the password or a second factor has been checked:
I<completed>, I<additional-auth-needed> or I<setup-additional-auth-needed>.

If the patron does not own what is required, the second factor that they own is needed before they
can add a stronger one.

=cut

sub next_step {
    my ($self) = @_;

    my $requirement = $self->requirement;
    my $used_method = $self->{used_method};

    return 'completed' if $requirement eq 'disabled' || $used_method && $self->is_met_by($used_method);
    return 'additional-auth-needed'
        if $self->_has_second_factor && ( !$used_method || $self->_accepted_methods );
    return $requirement eq 'enabled' ? 'completed' : 'setup-additional-auth-needed';
}

=head3 accepts_code

    if ( $policy->accepts_code ) { ... }

Returns true if the patron can use a code for the second step, from an app or by email.

=cut

sub accepts_code {
    my ($self) = @_;

    return ( any { $_ eq 'otp' } $self->_accepted_methods ) ? 1 : 0;
}

=head3 accepted_credentials

    my $credentials = $policy->accepted_credentials;

Returns the passkeys and security keys that the patron can use for the second step, as a
I<Koha::WebauthnCredentials> object.

=cut

sub accepted_credentials {
    my ($self) = @_;

    my %is_accepted = map { $_ => 1 } $self->_accepted_methods;
    my $credentials = $self->_usable_credentials;
    my @ids         = map { $_->id } grep { $is_accepted{ $_->method } } $credentials->as_list;

    return $credentials->search( { webauthn_credential_id => \@ids } );
}

=head3 can_add

    if ( $policy->can_add($method) ) { ... }

Returns true if this method can be added to the account. It has to meet the requirement. The password
is enough for the first one only. Then one of them has to be used to log in before there can be
another.

A code is never replaced, it has to be removed first.

=cut

sub can_add {
    my ( $self, $method ) = @_;

    return 0 if $self->requirement eq 'disabled' || !$self->is_met_by($method);
    return 1 if !$self->_has_second_factor;
    return 0 if $method eq 'otp' && $self->{patron}->secret;
    return $self->{used_method} ? 1 : 0;
}

=head3 can_remove

    if ( $policy->can_remove($credential) ) { ... }

After removing this key, will the next login accept a code or another key the patron has used before?
The last method is removed by disabling two-factor authentication.

=cut

sub can_remove {
    my ( $self, $credential ) = @_;

    my @remaining = grep { $_->id != $credential->id } $self->_usable_credentials->as_list;
    return $self->_can_log_in_with( $self->{patron}->secret, @remaining );
}

=head3 can_remove_codes

    if ( $policy->can_remove_codes ) { ... }

Returns true if the patron has set up codes and can log in without them, with a passkey or security key
that has already been used.

=cut

sub can_remove_codes {
    my ($self) = @_;

    return 0 unless $self->{patron}->secret;
    return $self->_can_log_in_with( 0, $self->_usable_credentials->as_list );
}

=head3 can_disable

    if ( $policy->can_disable ) { ... }

Returns true if patrons can disable two-factor authentication for themselves. Not if it is required:
the password alone would then be enough to set it up again at the next login. A superlibrarian can
still disable it for them.

=cut

sub can_disable {
    my ($self) = @_;

    return $self->requirement eq 'enabled' ? 1 : 0;
}

=head2 Internal methods

=head3 _has_second_factor

Returns true if the password is not enough. This is only undone by I<reset_2fa> in L<Koha::Patron>, a
patron import can change I<auth_method> and leave the passkeys and security keys.

=cut

sub _has_second_factor {
    my ($self) = @_;

    return $self->{patron}->auth_method eq 'two-factor' || $self->{patron}->webauthn_credentials->count;
}

=head3 _accepted_methods

Returns the methods to ask for in the second step: all that the patron owns and that meet the
requirement. If none of them does, it is the strongest one, unless a method has been used already.

=cut

sub _accepted_methods {
    my ($self) = @_;

    return $self->_select_methods( $self->{used_method}, $self->{patron}->secret, $self->_usable_credentials->as_list );
}

=head3 _select_methods

Choose among the available methods for the current login or for the next one after a removal.

=cut

sub _select_methods {
    my ( $self, $used_method, $has_code, @keys ) = @_;

    my %owned = map { $_->method => 1 } @keys;
    $owned{otp} = 1 if $has_code;

    my @methods = sort { $STRENGTH{$b} <=> $STRENGTH{$a} } keys %owned;

    return grep { $self->is_met_by($_) || ( $_ eq $methods[0] && !$used_method ) } @methods;
}

=head3 _can_log_in_with

For a new login no method has been used yet. Only count a backup the next login will actually offer.

=cut

sub _can_log_in_with {
    my ( $self, $has_code, @keys ) = @_;

    my %accepted = map { $_ => 1 } $self->_select_methods( undef, $has_code, @keys );
    return 1 if $accepted{otp};
    return ( any { $_->last_used_date && $accepted{ $_->method } } @keys ) ? 1 : 0;
}

=head3 _usable_credentials

=cut

sub _usable_credentials {
    my ($self) = @_;

    return $self->{patron}->webauthn_credentials->filter_by_usable;
}

1;
