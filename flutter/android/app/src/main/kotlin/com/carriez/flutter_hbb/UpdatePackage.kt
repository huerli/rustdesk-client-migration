package com.carriez.flutter_hbb

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.os.Build
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.jar.JarFile
import java.util.zip.ZipFile

internal class PackageCheckException(val reason: String) : Exception(reason)

/** Only accept same-signer, same-application upgrades from the private update cache. */
internal class UpdatePackage(private val app: Context, private val root: File) {
    private val pm = app.packageManager
    private val installer = pm.packageInstaller

    private fun checkPkg(condition: Boolean, reason: String) {
        if (!condition) throw PackageCheckException(reason)
    }

    @Suppress("DEPRECATION")
    private fun PackageInfo.code(): Long =
        if (Build.VERSION.SDK_INT >= 28) longVersionCode else versionCode.toLong()

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun Array<Signature>?.toDigests(): Set<String> =
        this?.map { sha256Hex(it.toByteArray()) }?.toSet().orEmpty()

    @Suppress("DEPRECATION")
    private fun PackageInfo.signerDigests(): Set<String> {
        if (Build.VERSION.SDK_INT >= 28) {
            signingInfo?.let { info ->
                val active = info.apkContentsSigners.toDigests()
                if (active.isNotEmpty()) return active
                val history = info.signingCertificateHistory.toDigests()
                if (history.isNotEmpty()) return history
            }
        }
        return signatures.toDigests()
    }

    @Suppress("DEPRECATION")
    private fun packageInfo(pkgName: String, flags: Int): PackageInfo =
        if (Build.VERSION.SDK_INT >= 33) {
            pm.getPackageInfo(pkgName, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            pm.getPackageInfo(pkgName, flags)
        }

    @Suppress("DEPRECATION")
    private fun archiveInfo(path: String, flags: Int): PackageInfo? =
        if (Build.VERSION.SDK_INT >= 33) {
            pm.getPackageArchiveInfo(path, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            pm.getPackageArchiveInfo(path, flags)
        }

    // Some Android 13-16 / OEM ROMs (e.g. HyperOS/MIUI) return null signingInfo from
    // getPackageArchiveInfo(). Fall back to cryptographically verifying a signed JAR entry.
    private fun jarSignerDigests(file: File): Set<String> {
        return JarFile(file, true).use { jar ->
            val entry = jar.getJarEntry("AndroidManifest.xml") ?: return emptySet()
            val buf = ByteArray(16 * 1024)
            jar.getInputStream(entry).use { stream ->
                while (stream.read(buf) >= 0) {
                    // Drain stream so JarFile completes signature verification.
                }
            }
            val signers = entry.codeSigners
                ?.mapNotNull { it.signerCertPath?.certificates?.firstOrNull()?.encoded }
                ?.map { sha256Hex(it) }
                ?.toSet()
                .orEmpty()
            if (signers.isNotEmpty()) signers
            else entry.certificates?.firstOrNull()?.let { setOf(sha256Hex(it.encoded)) }.orEmpty()
        }
    }

    @Suppress("DEPRECATION")
    fun inspect(info: JSONObject): File {
        val requested = info.getString("version")
        val file = File(info.getString("installer_path")).canonicalFile
        checkPkg(
            file.startsWith(root.canonicalFile) && file.isFile &&
                file.name.endsWith(".apk") && file.length() == info.getLong("size"),
            "apk_path_or_size"
        )
        val flags = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val current = packageInfo(app.packageName, flags)
        val next = archiveInfo(file.path, flags) ?: archiveInfo(file.path, 0)
            ?: throw PackageCheckException("apk_parse_null")
        checkPkg(
            next.packageName == current.packageName && next.versionName == requested,
            "apk_meta:${next.packageName}/${next.versionName}"
        )
        checkPkg(
            next.code() > current.code(),
            "apk_code:${next.code()}<=${current.code()}"
        )
        val appInfo = next.applicationInfo ?: throw PackageCheckException("apk_no_appinfo")
        checkPkg(appInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0, "apk_debuggable")
        val trusted = current.signerDigests()
        checkPkg(trusted.isNotEmpty(), "apk_current_signer_empty")
        val nextSigners = next.signerDigests().ifEmpty { jarSignerDigests(file) }
        checkPkg(nextSigners.isNotEmpty(), "apk_next_signer_empty")
        checkPkg(
            nextSigners == trusted,
            "apk_signer_mismatch:${nextSigners.first().take(8)}!=${trusted.first().take(8)}"
        )
        val abi = when (info.getString("arch")) {
            "arm64" -> "arm64-v8a"
            "armv7" -> "armeabi-v7a"
            "x64" -> "x86_64"
            else -> throw PackageCheckException("apk_unsupported_abi")
        }
        ZipFile(file).use { zip ->
            for (lib in listOf("librustdesk.so", "libflutter.so", "libapp.so")) {
                checkPkg(zip.getEntry("lib/$abi/$lib") != null, "apk_missing:$abi/$lib")
            }
        }
        return file
    }

    // The session is not committed until the Activity rechecks that it is safe
    // to leave the app. Never expose a file URI or a public download directory.
    fun stage(file: File, cancelled: () -> Boolean): Int {
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(app.packageName)
        params.setSize(file.length())
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            params.setPackageSource(PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE)
        }
        val id = installer.createSession(params)
        var complete = false
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, file.length()).use { out ->
                    file.inputStream().use { input ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            check(!cancelled())
                            val count = input.read(buffer)
                            if (count < 0) break
                            out.write(buffer, 0, count)
                        }
                    }
                    session.fsync(out)
                }
            }
            complete = true
            return id
        } finally {
            if (!complete) installer.abandonSession(id)
        }
    }
}
