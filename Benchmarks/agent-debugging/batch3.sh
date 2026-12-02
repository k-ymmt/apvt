#!/bin/zsh
# perf: apvt 0.8.0 (newapvt-bin, apvt perf) against no apvt, run side by side as in batch.sh,
# then graded one at a time (grade.sh uses the apvt simulator). ShopApp is removed from both
# simulators before each pair, so no trial starts with an earlier trial's (fixed) build installed.
cd ${0:A:h}
read A N < sims.txt
for t in 1 2 3; do
  for u in $A $N; do xcrun simctl terminate $u dev.bench.shop 2>/dev/null; xcrun simctl uninstall $u dev.bench.shop; done
  ./run.sh perf apvt $t & ./run.sh perf noapvt $t & wait
done
for t in 1 2 3; do ./grade.sh perf-apvt-$t; ./grade.sh perf-noapvt-$t; done
echo done
