use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;

my $tmp = tempdir( CLEANUP => 1 );
sub script {
    my ($path) = @_;
    open my $fh, '<', "$FindBin::Bin/../debian/$path" or die $!;
    local $/;
    my $text = <$fh>;
    $text =~ s{/etc/default/koha-common}{$tmp/defaults}g;
    return $text;
}

# Run only the migration function. Never invoke the legacy process sweep.
my ($migration) = script('koha-systemd.postinst') =~ /^(enable_existing_instances\(\) \{.*?^\})/ms;
die 'Migration function missing' unless $migration;
$migration =~ s/koha-list/koha_list/g;
my $guard = script('systemd/koha-systemd-ctl');
my $stubs = <<'SH';
systemctl() { echo "$*"; }
koha_list() {
    case "$*" in
        --enabled) printf 'alpha\nbeta\n' ;;
        '--enabled --elasticsearch') echo alpha ;;
    esac
}
SH

for my $case ( [ missing => undef ], [ empty => '' ], [ off => 'no' ], [ on => 'yes' ] ) {
    my ( $label, $switch ) = @$case;
    local $ENV{USE_ZEBRA_SEARCH};
    delete $ENV{USE_ZEBRA_SEARCH};
    open my $fh, '>', "$tmp/defaults" or die $!;
    print {$fh} "USE_INDEXER_DAEMON=no\n";
    print {$fh} "USE_ZEBRA_SEARCH=\"$switch\"\n" if defined $switch;
    close $fh or die $!;
    my $on = ( $switch // '' ) eq 'yes';
    open my $run, '-|', '/bin/sh', '-ec',
        "$stubs\nDEFAULTS='$tmp/defaults'\n$migration\nenable_existing_instances\n" or die $!;
    my @units = <$run>;
    ok( close($run), "$label migration succeeded" );
    is_deeply( [ grep { /koha-zebra\@/ } @units ],
        $on ? [ map { "enable koha-zebra\@$_.service\n" } qw(alpha beta) ] : [],
        "$label Zebra links" );
    ok( scalar(grep { /^enable koha-es-indexer\@alpha\.service$/ } @units), "$label ES preserved" );
    ok( !scalar(grep { /koha-indexer\@/ } @units), "$label legacy indexer off" );
    is( system( '/bin/bash', '-c', "$stubs\n$guard", 'ctl', 'zebra-enabled' ),
        $on ? 0 : 256, "$label service guard agrees" );
}
done_testing;
