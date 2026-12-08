use utf8;
package Koha::Schema::Result::WebauthnCredential;

# Created by DBIx::Class::Schema::Loader
# DO NOT MODIFY THE FIRST PART OF THIS FILE

=head1 NAME

Koha::Schema::Result::WebauthnCredential

=cut

use strict;
use warnings;

use base 'DBIx::Class::Core';

=head1 TABLE: C<webauthn_credentials>

=cut

__PACKAGE__->table("webauthn_credentials");

=head1 ACCESSORS

=head2 webauthn_credential_id

  data_type: 'integer'
  is_auto_increment: 1
  is_nullable: 0

primary key

=head2 borrowernumber

  data_type: 'integer'
  is_foreign_key: 1
  is_nullable: 0

foreign key to borrowers.borrowernumber

=head2 credential_id

  data_type: 'varbinary'
  is_nullable: 0
  size: 1024

WebAuthn credential identifier

=head2 public_key

  data_type: 'varbinary'
  is_nullable: 0
  size: 1024

COSE public key for the credential

=head2 rp_id

  data_type: 'varchar'
  is_nullable: 0
  size: 255

host name of the staff interface the credential was created for

=head2 sign_count

  data_type: 'integer'
  default_value: 0
  extra: {unsigned => 1}
  is_nullable: 0

signature counter for replay detection

=head2 backup_eligible

  data_type: 'tinyint'
  is_nullable: 0

can the credential be copied to other devices

=head2 passwordless

  data_type: 'tinyint'
  default_value: 0
  is_nullable: 0

can the credential be used to log in without a password

=head2 transports

  data_type: 'varchar'
  is_nullable: 1
  size: 255

comma-separated list of authenticator transports

=head2 nickname

  data_type: 'varchar'
  is_nullable: 1
  size: 255

user-assigned name for the credential

=head2 created_date

  data_type: 'timestamp'
  datetime_undef_if_invalid: 1
  default_value: current_timestamp
  is_nullable: 0

date and time the credential was registered

=head2 last_used_date

  data_type: 'datetime'
  datetime_undef_if_invalid: 1
  is_nullable: 1

date and time the credential was last used to authenticate

=cut

__PACKAGE__->add_columns(
  "webauthn_credential_id",
  { data_type => "integer", is_auto_increment => 1, is_nullable => 0 },
  "borrowernumber",
  { data_type => "integer", is_foreign_key => 1, is_nullable => 0 },
  "credential_id",
  { data_type => "varbinary", is_nullable => 0, size => 1024 },
  "public_key",
  { data_type => "varbinary", is_nullable => 0, size => 1024 },
  "rp_id",
  { data_type => "varchar", is_nullable => 0, size => 255 },
  "sign_count",
  {
    data_type => "integer",
    default_value => 0,
    extra => { unsigned => 1 },
    is_nullable => 0,
  },
  "backup_eligible",
  { data_type => "tinyint", is_nullable => 0 },
  "passwordless",
  { data_type => "tinyint", default_value => 0, is_nullable => 0 },
  "transports",
  { data_type => "varchar", is_nullable => 1, size => 255 },
  "nickname",
  { data_type => "varchar", is_nullable => 1, size => 255 },
  "created_date",
  {
    data_type => "timestamp",
    datetime_undef_if_invalid => 1,
    default_value => \"current_timestamp",
    is_nullable => 0,
  },
  "last_used_date",
  {
    data_type => "datetime",
    datetime_undef_if_invalid => 1,
    is_nullable => 1,
  },
);

=head1 PRIMARY KEY

=over 4

=item * L</webauthn_credential_id>

=back

=cut

__PACKAGE__->set_primary_key("webauthn_credential_id");

=head1 UNIQUE CONSTRAINTS

=head2 C<credential_id>

=over 4

=item * L</credential_id>

=back

=cut

__PACKAGE__->add_unique_constraint("credential_id", ["credential_id"]);

=head1 RELATIONS

=head2 borrowernumber

Type: belongs_to

Related object: L<Koha::Schema::Result::Borrower>

=cut

__PACKAGE__->belongs_to(
  "borrowernumber",
  "Koha::Schema::Result::Borrower",
  { borrowernumber => "borrowernumber" },
  { is_deferrable => 1, on_delete => "CASCADE", on_update => "CASCADE" },
);


# Created by DBIx::Class::Schema::Loader v0.07052 @ 2026-12-08 09:35:29
# DO NOT MODIFY THIS OR ANYTHING ABOVE! md5sum:smieh746s+jgFR09QORaaQ

__PACKAGE__->add_columns(
    '+backup_eligible' => { is_boolean => 1 },
    '+passwordless'    => { is_boolean => 1 },
);

=head2 koha_object_class

Returns the Koha Object class name for this result class

=cut

sub koha_object_class {
    return 'Koha::WebauthnCredential';
}

=head2 koha_objects_class

Returns the Koha Objects class name for this result class

=cut

sub koha_objects_class {
    return 'Koha::WebauthnCredentials';
}

1;
