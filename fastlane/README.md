fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios screenshots

```sh
[bundle exec] fastlane ios screenshots
```

Take App Store screenshots

### ios upload_metadata

```sh
[bundle exec] fastlane ios upload_metadata
```

Upload screenshots and metadata to App Store Connect

### ios beta

```sh
[bundle exec] fastlane ios beta
```

Build and upload to TestFlight / App Store Connect

### ios ship_upload

```sh
[bundle exec] fastlane ios ship_upload
```

Archive and upload using the repository distribution script

### ios asc_build_status

```sh
[bundle exec] fastlane ios asc_build_status
```

Print uploaded build processing status

### ios ship_submit

```sh
[bundle exec] fastlane ios ship_submit
```

Submit a prepared review draft after explicit confirmation

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
