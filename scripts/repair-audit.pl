#!/usr/bin/perl
# macOS system Perl. Run with Spoon idle. Optional arguments: LABEL=/path/to/healthy/copy
use strict;
use warnings;
use DBI;
use Digest::SHA;
use Cwd qw(realpath);

my $home = $ENV{SPOON_HOME} || "$ENV{HOME}/Spoon";
my %roots;
for (@ARGV) {
    my ($label, $dir) = split /=/, $_, 2;
    die "Expected LABEL=/path/to/healthy/copy\n" unless defined $dir && -d $dir;
    $roots{$label} = realpath($dir) or die "Cannot resolve reference folder\n";
}
open my $log, '<', "$home/spoon.log" or die "Cannot read $home/spoon.log: $!\n";
my $db = DBI->connect('dbi:SQLite:dbname=' . "$home/catalog.sqlite", '', '', {
    RaiseError => 1, PrintError => 0, sqlite_open_flags => 1, # SQLITE_OPEN_READONLY
});
$db->do('PRAGMA query_only=ON');
$db->do('BEGIN');

# The log predates some renames. Consider every possible successor, including label reuse.
my $renames = $db->selectcol_arrayref("SELECT detail FROM events WHERE kind='rename' ORDER BY id");
my $lookup = $db->prepare('SELECT c.id,c.sha256,c.stage_path,c.state FROM drives d JOIN files f ON f.drive_id=d.id JOIN contents c ON c.id=f.content_id WHERE d.label=? AND f.path=?');
my $files = $db->prepare('SELECT d.label,f.path FROM files f JOIN drives d ON d.id=f.drive_id WHERE f.content_id=?');
my ($hits, $unresolved, $groups, $shared, $unchecked, $different, $bad_stage) = (0) x 7;
my (%seen, %needed);

sub display {
    my ($s) = @_;
    $s =~ s/[\x00-\x1f\x7f]/?/g;
    return $s;
}

sub digest {
    my ($root, $file) = @_;
    return '' unless defined $root && defined $file && -f $file;
    my $resolved = realpath($file);
    return '' unless defined $resolved && index($resolved, "$root/") == 0;
    open my $fh, '<', $resolved or return '';
    return eval { Digest::SHA->new(256)->addfile($fh)->hexdigest } || '';
}

print "Checking logged repairs against the local catalog. No changes will be made.\n";
while (<$log>) {
    next unless /read cleanly this time/;
    ++$hits;
    unless (/^([A-Za-z0-9_.-]+): (.+) read cleanly this time; the copy with holes is replaced\r?$/) {
        ++$unresolved;
        print "Unrecognized log entry at line $.\n";
        next;
    }
    my ($label, $path) = ($1, $2);
    my %labels = ($label => 1);
    for my $rename (@$renames) {
        my ($old, $new) = split /\t/, $rename;
        $labels{$new} = 1 if $labels{$old};
    }
    my $found = 0;
    for my $candidate (sort keys %labels) {
        $lookup->execute($candidate, $path);
        my ($id, $hash, $stage, $state) = $lookup->fetchrow_array;
        $lookup->finish;
        next unless defined $id;
        ++$found;
        next if $seen{$id}++;
        ++$groups;
        print "\nRepair: ", display("$label: $path"), "\n";
        my $discs = $db->selectcol_arrayref(q{SELECT DISTINCT d.label || ' (' || d.state || ')' FROM pieces p JOIN discs d ON d.id=p.disc_id WHERE p.content_id=?}, undef, $id);
        print "Catalog discs: ", display(join(', ', @$discs) || 'none'), "\n";
        if ($state ne 'verified' || (defined $stage && length $stage)) {
            my $actual = digest(realpath("$home/staging"), $stage);
            print !$actual ? "Stage unavailable\n" : $actual eq $hash ? "Stage matches catalog\n" : "Stage DIFFERS from catalog\n";
            ++$bad_stage if $actual ne $hash;
        }
        $files->execute($id);
        my $count = 0;
        while (my ($drive, $name) = $files->fetchrow_array) {
            next if $drive eq $candidate && $name eq $path;
            ++$count;
            my $root = $roots{$drive};
            my $actual = defined $root && $name !~ m{(?:^|/)\.\.(?:/|$)|^/|\.rsrcfork(?:~fork\d+)?$} ? digest($root, "$root/$name") : '';
            my $status = !$actual ? 'Unchecked' : $actual eq $hash ? 'Matches catalog' : 'DIFFERS from catalog';
            ++$unchecked unless $actual;
            $needed{$drive}++ unless $actual && $actual eq $hash;
            ++$different if $actual && $actual ne $hash;
            print "  $status: ", display("$drive: $name"), "\n";
        }
        ++$shared if $count;
    }
    if ($found != 1) {
        ++$unresolved;
        print "Unresolved log entry ($found matches): ", display("$label: $path"), "\n";
    }
}
die "Could not finish reading the log\n" unless eof $log;
$db->do('ROLLBACK');
$db->disconnect;
print "Drives to check: ", display(join(', ', sort keys %needed)), "\n" if %needed;
print "\nLog hits: $hits | Unique copies: $groups | Shared: $shared | Unresolved: $unresolved\n";
print "Other names unchecked: $unchecked | Different: $different | Stage issues: $bad_stage\n";
print "Only logged repairs and current catalog links were checked. Disc bytes were not read.\n";
print(!$hits || $unresolved || $unchecked || $different || $bad_stage
    ? "Keep originals and pause new burns pending review.\n"
    : "No outstanding shared-copy concern found for these entries. Keep originals until verified.\n");
