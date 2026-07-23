# FaceAlterApp — local CI mirror (same settings as the GitHub workflow)
# Xcode .xcodeproj project; uses the default Xcode on this Mac (Xcode 27 beta).
SCHEME      := FaceAlterApp
DESTINATION := platform=macOS
CONFIG      := Debug

.PHONY: build test ci clean
build:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' build

test:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' test

ci: build test

clean:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) clean
