#!/bin/zsh
# The apvt of this checkout (apvt2) against no apvt, run side by side as in batch.sh.
cd ${0:A:h}
for t in 1 2 3; do ./run.sh ios apvt2 $t & ./run.sh ios noapvt $((t+3)) & wait; done
for t in 1 2 3; do ./run.sh ios2 apvt2 $t & ./run.sh ios2 noapvt $((t+3)) & wait; done
for t in 1 2 3; do ./run.sh mac apvt2 $t; ./run.sh mac noapvt $((t+3)); done
echo done
