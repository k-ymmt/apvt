#!/bin/zsh
cd ${0:A:h}
for t in 2 3; do ./run.sh ios apvt $t & ./run.sh ios noapvt $t & wait; done
for t in 1 2 3; do ./run.sh ios2 apvt $t & ./run.sh ios2 noapvt $t & wait; done
for t in 1 2 3; do ./run.sh mac apvt $t; ./run.sh mac noapvt $t; done
echo done
