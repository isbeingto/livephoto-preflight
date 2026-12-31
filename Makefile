FRAMEWORKS = -framework Foundation -framework AVFoundation -framework CoreImage -framework ImageIO \
             -framework CoreMedia -framework CoreVideo -framework CoreGraphics

all: build/preflight build/livepack

build/preflight: src/preflight.m
	@mkdir -p build
	clang -fobjc-arc -O2 -Wno-deprecated-declarations $< $(FRAMEWORKS) -o $@

build/livepack: src/livepack.swift src/metadata.swift
	@mkdir -p build build/pack-src
	@cp src/livepack.swift build/pack-src/main.swift
	swiftc -O -suppress-warnings build/pack-src/main.swift src/metadata.swift -o $@

test: all
	bash examples/test.sh

clean:
	rm -rf build

.PHONY: all test clean
