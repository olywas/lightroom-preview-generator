return {
    LrSdkVersion = 15.0,
    LrSdkMinimumVersion = 15.0,
    LrToolkitIdentifier = 'com.previewgenerator.lightroom',
    LrPluginName = 'Preview Generator',
    VERSION = { major = 0, minor = 1, revision = 2, build = 0 },
    LrLibraryMenuItems = {
        { title = LOC '$$$/PreviewGenerator/Menu/Generate=Preview Generator – Generate previews', file = 'GeneratePreviews.lua' },
        { title = LOC '$$$/PreviewGenerator/Menu/Check=Preview Generator – Check for updates', file = 'CheckUpdates.lua' },
    },
}
