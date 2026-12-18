# Source after changing to the project root. The standalone AppKit probes link
# the same exception-safe Core Animation bridge as the SwiftPM executable.
mkdir -p .build
if [[ ! -f .build/material.o || Sources/MaterialSupport/MaterialSupport.m -nt .build/material.o || Sources/MaterialSupport/include/MaterialSupport.h -nt .build/material.o ]]; then
    _material_tmp=".build/material.$$.o"
    clang -mmacosx-version-min=14.0 -fobjc-arc -fmodules -ISources/MaterialSupport/include -c Sources/MaterialSupport/MaterialSupport.m -o "$_material_tmp"
    mv -f "$_material_tmp" .build/material.o
fi
material=(-ISources/MaterialSupport/include .build/material.o)
