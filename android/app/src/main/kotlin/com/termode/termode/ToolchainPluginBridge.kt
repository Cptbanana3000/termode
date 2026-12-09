package com.termode.termode

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.os.Build
import android.system.Os
import java.io.File
import java.security.MessageDigest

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
                    "executables" to executables
                )
            )
        }
        return results
    }

    fun syncPluginSymlinks(
        context: Context,
        mounts: Map<String, String>,
        libDirs: List<String>
    ): Map<String, Any?> {
        val usrDir = File(context.filesDir, "usr").apply { mkdirs() }
        val binDir = File(usrDir, "bin").apply { mkdirs() }
        val etcDir = File(usrDir, "etc").apply { mkdirs() }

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
                if (linkFile.exists()) {
                    linkFile.delete()
                }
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

        return mapOf(
            "mountedCommands" to mounted,
            "pluginLdPathCount" to uniqueLibDirs.size,
            "pluginLdPath" to uniqueLibDirs.joinToString(":")
        )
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
