# Source after changing to the project root. The standalone AppKit probes link
# the same exception-safe Core Animation bridge as the SwiftPM executable.
mkdir -p .build
clang -fobjc-arc -fmodules -ISources/MaterialSupport/include -c Sources/MaterialSupport/MaterialSupport.m -o .build/material.o
material=(-ISources/MaterialSupport/include .build/material.o)
