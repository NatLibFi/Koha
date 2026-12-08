use utf8;
package Koha::Schema::Result::WebauthnChallenge;

# Created by DBIx::Class::Schema::Loader
# DO NOT MODIFY THE FIRST PART OF THIS FILE

=head1 NAME

Koha::Schema::Result::WebauthnChallenge

=cut

use strict;
use warnings;

use base 'DBIx::Class::Core';

=head1 TABLE: C<webauthn_challenges>

=cut

__PACKAGE__->table("webauthn_challenges");

=head1 ACCESSORS

=head2 challenge

  data_type: 'varchar'
  is_nullable: 0
  size: 43

random value the authenticator has to sign

=head2 session_id

  data_type: 'varchar'
  is_nullable: 0
  size: 32

session the challenge was created for

=head2 expires

  data_type: 'integer'
  extra: {unsigned => 1}
  is_nullable: 0

expiration time in seconds

=cut

__PACKAGE__->add_columns(
  "challenge",
  { data_type => "varchar", is_nullable => 0, size => 43 },
  "session_id",
  { data_type => "varchar", is_nullable => 0, size => 32 },
  "expires",
  { data_type => "integer", extra => { unsigned => 1 }, is_nullable => 0 },
);

=head1 PRIMARY KEY

=over 4

=item * L</challenge>

=back

=cut

__PACKAGE__->set_primary_key("challenge");


# Created by DBIx::Class::Schema::Loader v0.07052 @ 2026-12-08 09:35:29
# DO NOT MODIFY THIS OR ANYTHING ABOVE! md5sum:H0q6FkfE+hm+Q5m1ZYeVJQ


=head2 koha_object_class

Returns the Koha Object class name for this result class

=cut

sub koha_object_class {
    return 'Koha::WebauthnChallenge';
}

=head2 koha_objects_class

Returns the Koha Objects class name for this result class

=cut

sub koha_objects_class {
    return 'Koha::WebauthnChallenges';
}

1;
