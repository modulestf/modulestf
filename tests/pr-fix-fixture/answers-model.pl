#!/usr/bin/perl
# A second reading of "Which Answer Is in Force" and "Decisions" in the pull request fix skill's write-path.md, written
# from that text and not from fix-run.jq. It makes random runs and says what holds after each step, for t_prop of
# tests/pr-fix-test.sh to hold the library to.
# Usage: answers-model.pl <runs> <events file> <expected file>
# An event, one JSON object per line: review (every finding, some not to edit for, which closes the round before it),
# round (what it said on its items; done when its work is in the tree, else refused, for addresses or not), answer, which
# asks for work or leaves the code as it is, and stop (a compare that wrote what its findings show and ended before its
# review counted). r.y is the one rule of which the block itself is the question.
use strict; use warnings; use JSON::PP;
my ($runs, $evf, $exf) = @ARGV; my $js = JSON::PP->new->canonical; my ($T, $F) = (JSON::PP::true, JSON::PP::false);
open my $ev, '>', $evf or die; open my $ex, '>', $exf or die;
my $seed; sub rnd { $seed = ($seed * 1103515245 + 12345) % 2147483648; int($seed / 65536) % $_[0] }
my @BLOCK = ('', 'variable "A"', 'variable "B"'); my @ADDR = ('a.x', 'a.y'); my %RANK = (LOW => 0, MEDIUM => 1, HIGH => 2);
for my $run (1 .. $runs) {
  $seed = $run * 7919 + 17;
  my ($t, $basis, $open_round) = (0, 0, 0);   # rounds started, the last reviewed round, a round that waits for its review
  my (@reviews, @now, @answers, @said, %gone, %closed, %shows, @shown);
  my %find;                                   # id: the finding or comment
  my $n = 0; my $step = 0;
  my $emit = sub { print $ev $js->encode({run => $run, step => $step, @_}), "\n" };
  # a. What an answer belongs to: rule, file, block and the exact words; a comment is its id.
  my $who = sub { my $f = $find{$_[0]}; $f->{rule} ? join("\0", @$f{qw(rule file block text)}) : $_[0] };
  my $block = sub { my $f = $find{$_[0]}; $f->{rule} && $f->{block} ne '' ? "$f->{rule}|$f->{file}|$f->{block}" : '' };
  my $same_rule = sub { my ($x, $y) = map $find{$_}, @_; $x->{rule} && $y->{rule} && $x->{rule} eq $y->{rule} && $x->{file} eq $y->{file} };
  # b. The latest answer on exactly that.
  my $own = sub { my $w = $_[0]; my @a = grep { $_->{who} eq $w } @answers; $a[-1] };
  # e. The answer a finding in other words shows: the one it was shown with, as the user last gave it.
  my $sees = sub { my $s = $shows{$_[0]}; $s && !$own->($who->($_[0])) ? $own->($s) : undef };
  # c, d. Whether the user left a finding as it is: its own answer decides; with none, and for the rule of the block, the latest on the block.
  my $takes = sub { my $f = $find{$_[0]}; return undef if !$f->{rule}; my $a = $own->($who->($_[0]));
    if (!$a && $f->{rule} eq 'r.y' && $f->{intact} && $block->($_[0])) { my @b = grep { $block->($_->{item}) eq $block->($_[0]) } @answers; $a = $b[-1] } $a };
  my $left = sub { my $f = $find{$_[0]}; my $a = $takes->($_[0]);
    $a && $a->{leave} && $RANK{$f->{rating}} <= $RANK{$find{$a->{item}}{rating}} ? 1 : 0 };
  # An address may go when the last answer that names it says so.
  my $may = sub { my $x = shift; my $v = 0; for my $a (@answers) { $v = 1 if grep { $_ eq $x } @{$a->{remove}}; $v = 0 if grep { $_ eq $x } @{$a->{keep}} } $v };
  # What an answer still lets go: what no later answer keeps.
  my $lets = sub { my $a = shift; grep { my $x = $_; !grep { $_->{n} > $a->{n} && grep { $_ eq $x } @{$_->{keep}} } @answers } @{$a->{remove}} };
  # Carried out: the tree lost an address it let go, or a round whose work is in the tree applied its finding after it.
  my $did = sub { my $a = shift; (grep { $gone{$_} } @{$a->{remove}}) || grep { $_->{done} && $_->{say} eq 'apply' && $_->{round} > $a->{t} && $who->($_->{id}) eq $a->{who} } @said };
  my $question = sub { my $q = shift;         # a row of a round that waits for the user: until an answer on its own finding
    my $asks = $q->{say} =~ /^(needs-decision|unclear)$/ || (!$q->{done} && $q->{say} eq 'apply' && grep { !$may->($_) } @{$q->{refused}});
    $asks && !grep { $_->{t} >= $q->{round} && $_->{who} eq $who->($q->{id}) } @answers };
  my $few = $run % 2;                         # every other run has reviews of one or two findings, so blocks seldom repeat
  my $review = sub { my ($first) = @_;
    my @f = map { $n++; my $w = rnd(3); my @old = map { @$_ } @reviews; my $like = !$first && @old && rnd(4) ? $old[rnd(3) ? -1 - rnd(@old < 3 ? scalar @old : 3) : rnd(scalar @old)] : undef;   # most repeat one of the last reviews, or an older one
      my $x = $like ? {map { $_ => $like->{$_} } qw(rule file block text rating)}
        : {rule => rnd(3) ? 'r.x' : 'r.y', file => rnd(8) ? 'main.tf' : 'b.tf', block => $BLOCK[(0, 1, 1, 1, 2, 2)[rnd(6)]]};
      $x->{text} = "w$w" . ($w == 2 ? "\nFix: needs decision: a or b" : '') if !$like || rnd(2);
      $x->{rating} = (qw(LOW MEDIUM HIGH))[rnd(3)] if !$like || !rnd(3);   # the same words at another rating
      +{%$x, id => "F$n", intact => rnd(3) ? $T : $F, edit => ($first || rnd(5)) ? $T : $F, removes => rnd(8) ? undef : 'a.x'} } 1 .. ($few ? 1 + rnd(2) : rnd(4) + ($first ? 1 : 0));
    $find{$_->{id}} = $_ for @f; \@f };
  my $twice = sub { my ($k) = @_; for my $r (@reviews) { return 1 if 1 < grep { $block->($_->{id}) eq $k } @$r } 0 };
  my $words_twice = sub { my ($w) = @_; for my $r (@reviews) { return 1 if 1 < grep { $who->($_->{id}) eq $w } @$r } 0 };
  my $check = sub { my ($what) = @_; my @out; my %cur = map { $who->($_->{id}) => 1 } @now;
    for my $i (@now) { my $id = $i->{id}; my $w = $who->($id); my $a = $own->($w); my $s = $a ? undef : $takes->($id) // $sees->($id); my $d = $a // $s;
      # What the rounds said on this finding, and on the one whose answer it shows.
      my @own = grep { $who->($_->{id}) eq $w || $s && $who->($_->{id}) eq $s->{who} } @said;
      my @mine = grep { $question->($_) && !($a && $a->{t} >= $_->{round}) } @own;
      # What a round left open on a finding this review no longer has, of the rule and file: shown while there is no answer to show,
      # when the block is the same, one names none, or no finding of this review is on that block.
      my @other = $d || !$i->{rule} ? () : grep { my $q = $_; !$cur{$who->($q->{id})} && $same_rule->($q->{id}, $id) && $question->($q)
        && (!$block->($q->{id}) || $block->($q->{id}) eq $block->($id) || !grep { $_->{rule} && $block->($_->{id}) eq $block->($q->{id}) } @now) } @said;
      # An answer of an earlier review on the rule and file makes every other finding there a question; the last one is offered.
      my @before = $d || !$i->{rule} ? () : grep { $_->{basis} < $basis && $same_rule->($_->{item}, $id) } @answers;
      # An item a round left to a person stays a person's until the user says that no input changes, and is again once a round spoke after that.
      my $person = (grep { $_->{why} eq 'wrapper-inputs' } @own) && !($d && $d->{inputs} && !grep { $_->{round} > $d->{t} } @own);
      my $open = @mine || @other || @before || (!($d && ($a || $takes->($id))) && $i->{rule} && ($i->{text} =~ /needs decision:/ || $i->{removes}));
      push @out, join ' ', $id, $d ? $d->{choice} : '-', $open ? 'open' : '-', $person ? 'person' : '-', @before ? $before[-1]{choice} : '-', join(',', sort map { $_->{id} } @other) || '-', $left->($id) ? 'left' : '-' }
    # f. The work the user asked for and no round did, on findings this review does not have: still in the round's task.
    my @work = map { $_->{item} } grep { my $a = $_; $find{$a->{item}}{rule} && $own->($a->{who}) == $a && !$a->{leave} && !$did->($a) && !$cur{$a->{who}} } @answers;
    print $ex "$run.$step $what | ", join('; ', sort @out), ' | ', join(' ', grep { $may->($_) } @ADDR), ' | ', join(' ', sort @work), "\n" };
  my $f = $review->(1); $emit->(do => 'review', round => 0, findings => $f); push @reviews, $f; @now = (@$f, map { $n++; $find{"C$n"} = {id => "C$n", rule => '', text => 'c'} } 1 .. rnd(3));
  $emit->(do => 'comments', ids => [map { $_->{id} } grep { !$_->{rule} } @now]); $check->('review');
  for (1 .. 16) { $step++; my $e = rnd(10);
    if ($open_round && $e < 5) {              # the review of the round that is done: from here on it counts
      my $f = $review->(0); $emit->(do => 'review', round => $open_round, findings => $f);
      for my $q (grep { $_->{round} == $open_round } @said) { $closed{$q->{id}} = 1 if $q->{say} =~ /^(apply|already-addressed|duplicate|reject|out-of-scope|no-request)$/ }
      my @c = grep { !$_->{rule} && !$closed{$_->{id}} } values %find; push @reviews, $f; $basis = $open_round; $open_round = 0;
      # A finding with no answer of its own shows the latest one on its rule, file and block. Once a review held two there, only the one
      # these very words were shown with, and never when a review held those words there twice. One answer, one finding: the whole review competes.
      my (%by, %to);
      for my $x (@$f) { my $k = $block->($x->{id}); next if !$k || $own->($who->($x->{id})) || $words_twice->($who->($x->{id}));
        my $s; if ($twice->($k)) { my @p = grep { $who->($_->[0]) eq $who->($x->{id}) } @shown; $s = $p[-1][1] if @p } else { my @a = grep { $block->($_->{item}) eq $k } @answers; $s = $a[-1]{who} if @a }
        if (defined $s) { $by{$x->{id}} = $s; $to{$s}++ } }
      for my $x (map { $_->{id} } @$f) { next if !defined $by{$x} || $to{$by{$x}} > 1 || !$find{$x}{edit}; $shows{$x} = $by{$x}; push @shown, [$x, $by{$x}] }
      @now = ((grep { $_->{edit} } @$f), sort { $a->{id} cmp $b->{id} } @c); $check->('review');
    } elsif ($open_round && $e == 5) {        # a stop: what it wrote speaks of nothing
      $emit->(do => 'stop', round => $open_round + 0.5, findings => $review->(0)); $check->('stop');
    } elsif (!$open_round && $e < 5) {        # a round
      next if !@now; $t++; my $done = rnd(3) ? 1 : 0; my @no = $done ? () : grep { rnd(2) && !$may->($_) } @ADDR; my @rows;
      for my $i (@now) { next if rnd(4) == 0; my $c = !$i->{rule};
        my $say = (qw(apply reject needs-decision unclear already-addressed out-of-scope apply needs-decision), $c ? 'no-request' : 'duplicate')[rnd(9)];
        my $why = $say eq 'needs-decision' && !rnd(3) ? 'wrapper-inputs' : '';
        push @rows, {id => $i->{id}, say => $say, why => $why, round => $t, done => $done, refused => \@no} }
      push @said, @rows; my @lost = $done ? grep { !rnd(3) && $may->($_) && !$gone{$_} } @ADDR : (); $gone{$_} = 1 for @lost;
      $emit->(do => 'round', round => $t, done => $done ? $T : $F, rows => [map { {id => $_->{id}, decision => $_->{say}, reason => $_->{why} || undef} } @rows], refused => \@no, lost => \@lost);
      $open_round = $t if $done; $check->('round');
    } else {                                  # an answer of the user, on an item, or on an id an earlier review showed
      my @ids = map { $_->{id} } @now; if (rnd(2)) { my @s = grep { $find{$_}{rule} && $own->($who->($_)) } keys %find; @ids = @s if @s }
      next if !@ids; @ids = sort @ids; my $id = $ids[rnd(scalar @ids)]; my (@rm, @kp); my $lv = rnd(2);
      for my $x (@ADDR) { my $k = rnd(6); push @rm, $x if $k == 0 && !$lv; push @kp, $x if $k == 1 }
      my $keepin = $lv || !rnd(3) ? 1 : 0; my $c = "c$step"; my $old = $own->($who->($id));
      if (rnd(2) && $old) { for my $x ($lets->($old)) { push @kp, $x if !grep { $_ eq $x } @rm, @kp } }   # name what the first answer lets go, as the rule asks
      $emit->(do => 'answer', id => $id, choice => $c, leave => $lv ? $T : $F, remove => \@rm, keep => \@kp, inputs => $keepin ? $T : $F);
      # The id itself when it is an item; else, for one that was answered or showed an answer, the one item with its words; else the answered finding.
      my ($on) = grep { $_ eq $id } map { $_->{id} } @now; my $known = (grep { $_->{item} eq $id } @answers) || $shows{$id};
      my @like = grep { $who->($_) eq $who->($id) } map { $_->{id} } @now; $on = $like[0] if !$on && $known && @like == 1;
      $on = $id if !$on && grep { $_->{item} eq $id } @answers;
      my $why = ''; $why = 'refused' if (grep { $gone{$_} } @rm, @kp) || !$on || ($old && $did->($old));
      if (!$why && $old) { for my $x ($lets->($old)) { $why = 'refused' if !$gone{$x} && !grep { $_ eq $x } @rm, @kp } }
      if (!$why) { my %w = map { $_->{who} => 1 } @answers;
        my @beside = sort { $a->{n} <=> $b->{n} } grep { $block->($on) && $_->{who} ne $who->($on) && $block->($_->{item}) eq $block->($on) } map { $own->($_) } keys %w;
        push @answers, {n => scalar @answers, t => $t, basis => $basis, who => $who->($on), item => $on, leave => $lv, choice => $c, remove => \@rm, keep => \@kp, inputs => $keepin};
        $why = join ' ', 'on', $on, 'beside', map { $_->{choice} } @beside }
      $check->($why);
    } } }
