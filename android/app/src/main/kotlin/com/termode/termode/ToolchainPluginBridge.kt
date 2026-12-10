package com.termode.termode

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.os.Build
import android.system.Os
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.io.PushbackInputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.zip.GZIPInputStream

/**
 * Discovers W^X-compliant companion Termode Plugin APKs (`com.termode.PLUGIN`),
 * verifies signing certificates, mounts safe `$TERMODE_BIN` symlinks to plugin
 * `nativeLibraryDir` payloads, and performs real on-device W^X kernel probes.
 */
object ToolchainPluginBridge {
    const val PLUGIN_ACTION = "com.termode.PLUGIN"

    private val protectedBuiltinCommands = setOf(
        "sh", "bash", "curl", "jq", "rg", "sqlite3",
        "git", "node", "npm", "npx", "python", "python3", "pip", "pip3",
        "ssh", "scp", "sftp", "ssh-keygen", "ssh-keyscan", "ssh-agent", "ssh-add",
        "nano", "vim", "vi", "vimdiff", "tmux"
    )

    fun getSignerSha256(context: Context, packageName: String): String {
        return try {
            val pm = context.packageManager
            val pkgInfo: PackageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
            }
            val certBytes: ByteArray? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val signingInfo = pkgInfo.signingInfo
                val signers = signingInfo?.apkContentsSigners ?: signingInfo?.signingCertificateHistory
                signers?.firstOrNull()?.toByteArray()
            } else {
                @Suppress("DEPRECATION")
                pkgInfo.signatures?.firstOrNull()?.toByteArray()
            }
            if (certBytes == null) "" else sha256Hex(certBytes)
        } catch (_: Exception) {
            ""
        }
    }

    fun discoverPlugins(context: Context): List<Map<String, Any?>> {
        val pm = context.packageManager
        val selfSigner = getSignerSha256(context, context.packageName)
        val intent = Intent(PLUGIN_ACTION)
        val resolved = mutableListOf<ResolveInfo>()

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val flags = PackageManager.ResolveInfoFlags.of(PackageManager.GET_META_DATA.toLong())
                resolved.addAll(pm.queryIntentActivities(intent, flags))
                resolved.addAll(pm.queryIntentServices(intent, flags))
            } else {
                @Suppress("DEPRECATION")
                resolved.addAll(pm.queryIntentActivities(intent, PackageManager.GET_META_DATA))
                @Suppress("DEPRECATION")
                resolved.addAll(pm.queryIntentServices(intent, PackageManager.GET_META_DATA))
            }
        } catch (_: Exception) {
        }

        val seenPackages = mutableSetOf<String>()
        val results = mutableListOf<Map<String, Any?>>()

        for (ri in resolved) {
            val compMeta = ri.activityInfo?.metaData ?: ri.serviceInfo?.metaData
            val appInfo = ri.activityInfo?.applicationInfo ?: ri.serviceInfo?.applicationInfo ?: continue
            val pkgName = appInfo.packageName ?: continue
            if (!seenPackages.add(pkgName)) continue

            val appMeta = try {
                pm.getApplicationInfo(pkgName, PackageManager.GET_META_DATA).metaData
            } catch (_: Exception) {
                null
            }
            val meta = compMeta ?: appMeta
            val pluginId = meta?.getString("com.termode.plugin.id") ?: pkgName
            val displayName = meta?.getString("com.termode.plugin.name")
                ?: ri.loadLabel(pm).toString().ifBlank { pkgName }
            val declaredVersion = meta?.getString("com.termode.plugin.version")
            val versionName = declaredVersion ?: try {
                pm.getPackageInfo(pkgName, 0).versionName ?: "1.0.0"
            } catch (_: Exception) {
                "1.0.0"
            }
            val commandsCsv = meta?.getString("com.termode.plugin.commands") ?: ""
            val sysrootAsset = meta?.getString("com.termode.plugin.sysrootAsset") ?: ""
            val commandNames = commandsCsv
                .split(',')
                .map { it.trim() }
                .filter { it.isNotEmpty() && !protectedBuiltinCommands.contains(it) }

            val nativeLibDir = appInfo.nativeLibraryDir ?: ""
            val signerSha = getSignerSha256(context, pkgName)
            val trustedBySelf = selfSigner.isNotEmpty() && selfSigner == signerSha

            val executables = mutableListOf<Map<String, Any?>>()
            for (cmd in commandNames) {
                val candidates = listOf(
                    "libtermode_plugin_${cmd}_exec.so",
                    "lib${cmd}_exec.so"
                )
                var chosen = File(nativeLibDir, candidates.first())
                for (name in candidates) {
                    val f = File(nativeLibDir, name)
                    if (f.isFile) {
                        chosen = f
                        break
                    }
                }
                val exists = chosen.isFile
                val canExec = exists && chosen.canExecute()
                executables.add(
                    mapOf(
                        "command" to cmd,
                        "libraryName" to chosen.name,
                        "absolutePath" to chosen.absolutePath,
                        "exists" to exists,
                        "canExecute" to canExec,
                        "bytes" to if (exists) chosen.length() else 0L
                    )
                )
            }

            results.add(
                mapOf(
                    "packageName" to pkgName,
                    "pluginId" to pluginId,
                    "displayName" to displayName,
                    "version" to versionName,
                    "nativeLibraryDir" to nativeLibDir,
                    "signerSha256" to signerSha,
                    "trustedBySelfSignature" to trustedBySelf,
                    "sysrootAsset" to sysrootAsset,
                    "executables" to executables
                )
            )
        }
        return results
    }

    fun syncPluginSymlinks(
        context: Context,
        mounts: Map<String, String>,
        libDirs: List<String>,
        sysroots: List<Map<String, String>> = emptyList()
    ): Map<String, Any?> {
        val usrDir = File(context.filesDir, "usr").apply { mkdirs() }
        val binDir = File(usrDir, "bin").apply { mkdirs() }
        val etcDir = File(usrDir, "etc").apply { mkdirs() }
        val pluginsDataRoot = File(usrDir, "share/plugins").apply { mkdirs() }

        val mounted = mutableListOf<String>()
        for ((command, targetPath) in mounts) {
            if (command.isBlank() || protectedBuiltinCommands.contains(command)) continue
            val targetFile = File(targetPath)
            if (!targetFile.isFile) continue
            val linkFile = File(binDir, command)
            try {
                try {
                    val existing = Os.readlink(linkFile.absolutePath)
                    if (existing == targetFile.absolutePath) {
                        mounted.add(command)
                        continue
                    }
                } catch (_: Exception) {
                }
                runCatching { Os.remove(linkFile.absolutePath) }
                Os.symlink(targetFile.absolutePath, linkFile.absolutePath)
                mounted.add(command)
            } catch (_: Exception) {
            }
        }

        val uniqueLibDirs = libDirs
            .map { it.trim() }
            .filter { it.isNotEmpty() && File(it).isDirectory }
            .distinct()
        val ldFile = File(etcDir, "plugin-ld-path")
        ldFile.writeText(uniqueLibDirs.joinToString(":"))

        val extractedSysroots = mutableListOf<String>()
        val sysrootErrors = mutableListOf<String>()
        val pm = context.packageManager
        for (entry in sysroots) {
            val pluginId = (entry["pluginId"] ?: "").trim()
            val pkgName = (entry["packageName"] ?: "").trim()
            val assetName = (entry["asset"] ?: "").trim()
            val version = (entry["version"] ?: "1.0.0").trim()
            if (pluginId.isEmpty() || pkgName.isEmpty() || assetName.isEmpty()) continue
            val safePluginId = pluginId.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val targetDir = File(pluginsDataRoot, safePluginId)
            val stampFile = File(targetDir, ".sysroot-version")
            val stampValue = "$pkgName:$version:$assetName"
            if (stampFile.isFile && runCatching { stampFile.readText().trim() == stampValue }.getOrDefault(false)) {
                extractedSysroots.add(safePluginId)
                continue
            }
            try {
                if (targetDir.exists()) {
                    targetDir.deleteRecursively()
                }
                targetDir.mkdirs()
                val assets = pm.getResourcesForApplication(pkgName).assets
                val opened = try {
                    assets.open(assetName)
                } catch (e: Exception) {
                    if (assetName.endsWith(".tar.gz")) {
                        assets.open(assetName.removeSuffix(".gz"))
                    } else {
                        throw e
                    }
                }
                opened.use { rawStream ->
                    val pb = PushbackInputStream(BufferedInputStream(rawStream, 32768), 2)
                    val magic = ByteArray(2)
                    val n = pb.read(magic)
                    if (n > 0) pb.unread(magic, 0, n)
                    val isGzip = n == 2 && (magic[0].toInt() and 0xFF) == 0x1F && (magic[1].toInt() and 0xFF) == 0x8B
                    val tarStream: InputStream = if (isGzip) GZIPInputStream(pb) else pb
                    tarStream.use { ts ->
                        extractTarStream(ts, targetDir)
                    }
                }
                stampFile.writeText(stampValue)
                extractedSysroots.add(safePluginId)
            } catch (e: Exception) {
                sysrootErrors.add("$safePluginId: ${e.message ?: e.javaClass.simpleName}")
            }
        }

        return mapOf(
            "mountedCommands" to mounted,
            "pluginLdPathCount" to uniqueLibDirs.size,
            "pluginLdPath" to uniqueLibDirs.joinToString(":"),
            "extractedSysroots" to extractedSysroots,
            "sysrootErrors" to sysrootErrors
        )
    }

    private fun extractTarStream(input: InputStream, destRoot: File) {
        val canonicalRoot = destRoot.canonicalPath
        val header = ByteArray(512)
        val buffer = ByteArray(32768)
        var longNameOverride: String? = null
        var longLinkOverride: String? = null

        while (readExact(input, header, 512) == 512) {
            if (header.all { it.toInt() == 0 }) break
            val rawName = parseCString(header, 0, 100)
            val prefix = parseCString(header, 345, 155)
            val baseName = if (prefix.isNotEmpty() && rawName.isNotEmpty()) "$prefix/$rawName" else rawName
            val size = parseOctal(header, 124, 12)
            val typeFlag = header[156].toInt().toChar()

            if (typeFlag == 'L' || typeFlag == 'K') {
                val metaBytes = ByteArray(size.toInt())
                readExact(input, metaBytes, metaBytes.size)
                skipPadding(input, size)
                val metaStr = String(metaBytes, StandardCharsets.UTF_8).trimEnd('\u0000', '\n')
                if (typeFlag == 'L') longNameOverride = metaStr else longLinkOverride = metaStr
                continue
            }

            val entryName = longNameOverride ?: baseName
            val linkTarget = longLinkOverride ?: parseCString(header, 157, 100)
            longNameOverride = null
            longLinkOverride = null

            if (typeFlag == 'x' || typeFlag == 'g') {
                skipExact(input, size)
                skipPadding(input, size)
                continue
            }

            val cleaned = entryName.trimStart('/').trimStart('.').trimStart('/')
            if (cleaned.isNotEmpty() && !cleaned.contains("..")) {
                val outFile = File(destRoot, cleaned)
                if (outFile.canonicalPath == canonicalRoot ||
                    outFile.canonicalPath.startsWith(canonicalRoot + File.separator)
                ) {
                    when (typeFlag) {
                        '5' -> outFile.mkdirs()
                        '2' -> {
                            outFile.parentFile?.mkdirs()
                            if (linkTarget.isNotEmpty()) {
                                runCatching {
                                    if (outFile.exists()) outFile.delete()
                                    Os.symlink(linkTarget, outFile.absolutePath)
                                }
                            }
                        }
                        else -> {
                            outFile.parentFile?.mkdirs()
                            FileOutputStream(outFile).use { fos ->
                                var remaining = size
                                while (remaining > 0L) {
                                    val chunk = minOf(remaining, buffer.size.toLong()).toInt()
                                    val read = input.read(buffer, 0, chunk)
                                    if (read <= 0) break
                                    fos.write(buffer, 0, read)
                                    remaining -= read.toLong()
                                }
                            }
                        }
                    }
                }
            } else {
                skipExact(input, size)
            }
            skipPadding(input, size)
        }
    }

    private fun readExact(input: InputStream, buf: ByteArray, len: Int): Int {
        var offset = 0
        while (offset < len) {
            val read = input.read(buf, offset, len - offset)
            if (read < 0) break
            offset += read
        }
        return offset
    }

    private fun skipExact(input: InputStream, count: Long) {
        var remaining = count
        val scratch = ByteArray(4096)
        while (remaining > 0L) {
            val read = input.read(scratch, 0, minOf(remaining, scratch.size.toLong()).toInt())
            if (read <= 0) break
            remaining -= read.toLong()
        }
    }

    private fun skipPadding(input: InputStream, size: Long) {
        val rem = (512L - (size % 512L)) % 512L
        if (rem > 0L) {
            skipExact(input, rem)
        }
    }

    private fun parseCString(buf: ByteArray, offset: Int, len: Int): String {
        var end = offset
        val limit = minOf(offset + len, buf.size)
        while (end < limit && buf[end].toInt() != 0) end++
        return String(buf, offset, end - offset, StandardCharsets.UTF_8)
    }

    private fun parseOctal(buf: ByteArray, offset: Int, len: Int): Long {
        var result = 0L
        val str = parseCString(buf, offset, len).trim()
        for (ch in str) {
            if (ch in '0'..'7') {
                result = (result shl 3) + (ch - '0')
            }
        }
        return result
    }

    fun readPluginLdPath(usrDir: File): String {
        val ldFile = File(usrDir, "etc/plugin-ld-path")
        if (!ldFile.isFile) return ""
        return try {
            ldFile.readText().trim()
        } catch (_: Exception) {
            ""
        }
    }

    fun evaluateWxExecutionEnvironment(context: Context): Map<String, Any?> {
        val filesDir = context.filesDir.canonicalFile
        val tmpDir = File(filesDir, "tmp").apply { mkdirs() }
        val usrDir = File(filesDir, "usr").apply { mkdirs() }
        val binDir = File(usrDir, "bin").apply { mkdirs() }
        val nativeLibDir = context.applicationInfo.nativeLibraryDir ?: ""

        var writableExecBlocked = false
        var writableProbeError = ""
        val probeFile = File(tmpDir, ".termode_wx_probe_${System.currentTimeMillis()}.sh")
        try {
            probeFile.writeText("#!/system/bin/sh\necho ok\n")
            try {
                Os.chmod(probeFile.absolutePath, 0b111_000_000)
            } catch (_: Exception) {
                probeFile.setExecutable(true, true)
            }
            val proc = ProcessBuilder(probeFile.absolutePath).start()
            val exitCode = proc.waitFor()
            if (exitCode != 0) {
                writableExecBlocked = true
                writableProbeError = "Exited with code $exitCode"
            }
        } catch (e: Exception) {
            writableExecBlocked = true
            writableProbeError = e.message ?: e.javaClass.simpleName
        } finally {
            try {
                probeFile.delete()
            } catch (_: Exception) {
            }
        }

        var dataMountHasNoExec = false
        try {
            val mounts = File("/proc/self/mounts").readLines()
            for (line in mounts) {
                val parts = line.split(' ')
                if (parts.size >= 4 && (parts[1] == "/data" || parts[1] == "/data/user")) {
                    val opts = parts[3].split(',')
                    if (opts.contains("noexec")) {
                        dataMountHasNoExec = true
                    }
                }
            }
        } catch (_: Exception) {
        }

        val builtinExecNames = mapOf(
            "bash" to "libtermode_bash_exec.so",
            "git" to "libtermode_git_exec.so",
            "node" to "libtermode_node_exec.so",
            "python3" to "libtermode_python_exec.so",
            "ssh" to "libtermode_ssh_exec.so",
            "nano" to "libtermode_nano_exec.so",
            "vim" to "libtermode_vim_exec.so",
            "tmux" to "libtermode_tmux_exec.so"
        )
        val verifiedNativeCount = builtinExecNames.values.count { name ->
            val f = File(nativeLibDir, name)
            f.isFile && f.canExecute()
        }

        val compilerTools = listOf("clang", "gcc", "tcc", "make", "cmake")
        val detectedCompilers = compilerTools.filter { cmd ->
            val f = File(binDir, cmd)
            f.exists()
        }

        val discoveredPlugins = discoverPlugins(context)

        return mapOf(
            "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown"),
            "targetSdk" to context.applicationInfo.targetSdkVersion,
            "androidSdkInt" to Build.VERSION.SDK_INT,
            "nativeLibraryDir" to nativeLibDir,
            "writableStoragePath" to tmpDir.absolutePath,
            "writableStorageExecBlocked" to writableExecBlocked,
            "writableStorageProbeError" to writableProbeError,
            "dataMountNoExec" to dataMountHasNoExec,
            "trustedSignerSha256" to getSignerSha256(context, context.packageName),
            "verifiedNativeBinaries" to verifiedNativeCount,
            "expectedNativeBinaries" to builtinExecNames.size,
            "discoveredPluginCount" to discoveredPlugins.size,
            "detectedCompilers" to detectedCompilers,
            "compilerInstalled" to detectedCompilers.isNotEmpty()
        )
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }
}
