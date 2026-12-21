.PHONY: bundle bundle-host build test benchmark clean

HOST_TARGET := $(shell (rustc -vV 2>/dev/null || mise exec rust -- rustc -vV 2>/dev/null) | sed -n 's/^host: //p')
BENCHMARK_FLAGS ?=

bundle:
	./scripts/build-artifactbundle.sh

# The artifact bundle must contain a variant for the host triple, or SwiftPM
# refuses to build (on Linux as well as on macOS).
bundle-host:
	@test -n "$(HOST_TARGET)" || (echo "error: rustc not found" >&2; exit 1)
	TARGETS="$(HOST_TARGET)" ./scripts/build-artifactbundle.sh

build: bundle-host
	swift build

test:
	swift test

benchmark:
	swift package --package-path Benchmarks benchmark $(BENCHMARK_FLAGS)

clean:
	rm -rf .build Benchmarks/.build Artifacts rust/ferroni-ffi/target
