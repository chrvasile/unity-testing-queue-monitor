APP = Queue Monitor.app
SWIFTC = swiftc -swift-version 6 -target $(shell uname -m)-apple-macosx14.0 -module-cache-path .build/cache

.PHONY: all run test
all: .build/QueueMonitor Info.plist
	mkdir -p "$(APP)/Contents/MacOS"
	cp Info.plist "$(APP)/Contents/"
	cp .build/QueueMonitor "$(APP)/Contents/MacOS/QueueMonitor.new"
	mv "$(APP)/Contents/MacOS/QueueMonitor.new" "$(APP)/Contents/MacOS/QueueMonitor"
	codesign --force --sign - "$(APP)"

.build/QueueMonitor: Sources/*.swift
	mkdir -p .build
	$(SWIFTC) -O $^ -o $@

run: all
	open "$(APP)"

test: .build/QueueTests
	.build/QueueTests

.build/QueueTests: Sources/Queue.swift Sources/Conversation.swift Sources/UnityRun.swift Sources/Estimates.swift Sources/CleanupMotion.swift Tests/QueueTests.swift
	mkdir -p .build
	$(SWIFTC) $^ -o $@
