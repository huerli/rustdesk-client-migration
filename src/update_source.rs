use toolbox_updater::UpdaterConfig;

// All local clients and remote desktop updates use the same release channel.
pub(crate) const CONFIG: UpdaterConfig = UpdaterConfig {
    slug: "rustdesk-client-migration",
    asset_prefix: "rustdesk-client-migration",
    release_api: "https://64.81.112.231:9443/rustdesk-client-migration/latest.json",
    release_root: "https://64.81.112.231:9443/rustdesk-client-migration/releases",
    repo_releases_url: "https://github.com/huerli/rustdesk-client-migration/releases",
    windows_ext: "msi",
    linux_ext: "deb",
    macos_ext: "dmg",
};
