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

# Exercise configure OLD_VERSION with fake service commands. The upgrade
# must also handle activating units omitted by list-units --state=active.
my $upgrade = script('koha-systemd.postinst');
$upgrade =~ s/^stop_legacy_daemons\(\) \{.*?^\}/stop_legacy_daemons() { exit 91; }/ms
    or die 'Cannot isolate legacy process sweep';
$upgrade =~ s/koha-list/koha_list/g;
$upgrade =~ s/deb-systemd-invoke/invoke/g;
my $fake = <<'SH';
koha_list() {
    case "$*" in
        --enabled) printf 'alpha\nbeta\n' ;;
        '--enabled --elasticsearch') [ "$ES" = known ] || return 1; echo alpha ;;
    esac
}
systemctl() {
    case "$1" in
        is-enabled) [ "$LINK" = enabled ] ;;
        disable) echo "disable $2" ;;
        show) echo "$STATE" ;;
        list-units) echo 'koha-plack@alpha.service loaded active running' ;;
        daemon-reload) : ;;
        *) exit 92 ;;
    esac
}
invoke() { echo "$*" >&3; }
exec 3>&1
SH

for my $case (
    [ 'legacy retry', undef, 'enabled', 'activating', 'known', [qw(disable stop)] ],
    [ 'running', '', 'enabled', 'active', 'known', [qw(disable stop)] ],
    [ 'stale link', undef, 'enabled', 'inactive', 'known', ['disable'] ],
    [ 'manual start', undef, 'disabled', 'active', 'known', ['stop'] ],
    [ 'already clean', undef, 'disabled', 'inactive', 'known', [] ],
    [ 'explicit opt-in', 'yes', 'enabled', 'active', 'known', [] ],
    [ 'unknown backend', undef, 'enabled', 'active', 'unknown', [] ],
    [ 'explicit opt-out', 'no', 'enabled', 'active', 'unknown', [qw(disable stop)] ],
) {
    my ( $label, $switch, $link, $state, $es, $ops ) = @$case;
    local @ENV{qw(LINK STATE ES)} = ( $link, $state, $es );
    local $ENV{USE_ZEBRA_SEARCH};
    delete $ENV{USE_ZEBRA_SEARCH};
    open my $fh, '>', "$tmp/defaults" or die $!;
    print {$fh} "USE_INDEXER_DAEMON=no\n";
    print {$fh} "USE_ZEBRA_SEARCH=\"$switch\"\n" if defined $switch;
    close $fh or die $!;
    open my $run, '-|', '/bin/sh', '-c', "$fake\n$upgrade", 'postinst', 'configure', '1.0' or die $!;
    my @actions = <$run>;
    ok( close($run), "$label upgrade succeeded" );
    my @expected;
    for my $name ( ( $switch // '' ) eq 'no' ? qw(alpha beta) : 'alpha' ) {
        push @expected, map { "$_ koha-zebra\@$name.service\n" } @$ops;
    }
    push @expected, "try-restart koha-plack\@alpha.service\n";
    is_deeply( \@actions, \@expected, "$label exact upgrade effects" );
}
done_testing;
