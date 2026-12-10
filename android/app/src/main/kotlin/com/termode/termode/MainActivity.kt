package com.termode.termode

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.termode/native_shell"
    private var channel: MethodChannel? = null
    
    // Thread-safe mapping of active processes by tab sessionId
    private val activeProcesses = ConcurrentHashMap<String, Process>()
    private val ptyProcesses = ConcurrentHashMap<String, Process>()
    private val realPtyMasterFds = ConcurrentHashMap<String, Int>()
    private val realPtyPids = ConcurrentHashMap<String, Int>()
    private val realPtyExitFlags = ConcurrentHashMap<String, AtomicBoolean>()

    data class BackgroundServerEntry(
        val id: String,
        val pid: Int,
        val command: String,
        val arguments: List<String>,
        val workingDirectory: String,
        val startTime: Long,
        val process: Process,
        val stdoutBuilder: StringBuilder,
        val stderrBuilder: StringBuilder,
        @Volatile var detectedPort: Int? = null
    )
    private val backgroundServers = ConcurrentHashMap<String, BackgroundServerEntry>()

    private var pendingStorageResult: MethodChannel.Result? = null
    private val FOLDER_PICKER_REQUEST_CODE = 4222
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private val NOTIFICATION_PERMISSION_REQUEST_CODE = 4223

    @Volatile
    private var autoForegroundServiceEnabled: Boolean = true

    @Volatile
    private var keepScreenOnEnabled: Boolean = false

    @Volatile
    private var isDestroyingActivity: Boolean = false

    private var fgsReceiverRegistered: Boolean = false

    private val fgsBroadcastReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            if (action == TermodeForegroundService.ACTION_EXIT_REQUESTED) {
                stopAllRuntimeProcessesForExit()
                Handler(Looper.getMainLooper()).post {
                    channel?.invokeMethod("backgroundServiceStateChanged", buildBackgroundStatusMap())
                    channel?.invokeMethod("backgroundServiceExitRequested", null)
                }
            } else if (action == TermodeForegroundService.ACTION_STATE_CHANGED) {
                Handler(Looper.getMainLooper()).post {
                    channel?.invokeMethod("backgroundServiceStateChanged", buildBackgroundStatusMap())
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val filter = IntentFilter().apply {
            addAction(TermodeForegroundService.ACTION_STATE_CHANGED)
            addAction(TermodeForegroundService.ACTION_EXIT_REQUESTED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(fgsBroadcastReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(fgsBroadcastReceiver, filter)
        }
        fgsReceiverRegistered = true
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == NOTIFICATION_PERMISSION_REQUEST_CODE) {
            val res = pendingNotificationPermissionResult
            pendingNotificationPermissionResult = null
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            res?.success(granted)
            Handler(Looper.getMainLooper()).post {
                channel?.invokeMethod("backgroundServiceStateChanged", buildBackgroundStatusMap())
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == FOLDER_PICKER_REQUEST_CODE) {
            val result = pendingStorageResult
            pendingStorageResult = null
            if (result != null) {
                if (resultCode == RESULT_OK && data != null) {
                    val uri = data.data
                    if (uri != null) {
                        try {
                            val takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                            contentResolver.takePersistableUriPermission(uri, takeFlags)
                            
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            prefs.edit().putString("linked_uri", uri.toString()).apply()
                            
                            result.success(uri.toString())
                        } catch (e: Exception) {
                            result.error("PERMISSION_ERROR", "Failed to take persistable URI permission: ${e.message}", null)
                        }
                    } else {
                        result.error("PICK_FAILED", "URI was null", null)
                    }
                } else {
                    result.error("CANCELLED", "User cancelled folder picker", null)
                }
            }
        }
    }

    override fun onDestroy() {
        isDestroyingActivity = true
        if (fgsReceiverRegistered) {
            try {
                unregisterReceiver(fgsBroadcastReceiver)
            } catch (_: Exception) {
            }
            fgsReceiverRegistered = false
        }
        TermodeForegroundService.stop(this)
        realPtyExitFlags.clear()
        for (masterFd in realPtyMasterFds.values) {
            try {
                nativeClose(masterFd)
            } catch (e: Exception) {
                // ignore
            }
        }
        realPtyMasterFds.clear()

        for (pid in realPtyPids.values) {
            try {
                nativeKillProcessGroup(pid, 9)
            } catch (e: Exception) {
                // ignore
            }
        }
        realPtyPids.clear()

        for (process in ptyProcesses.values) {
            try {
                process.destroyForcibly()
            } catch (e: Exception) {
                // ignore
            }
        }
        ptyProcesses.clear()

        for (srv in backgroundServers.values) {
            try {
                srv.process.destroy()
                srv.process.destroyForcibly()
            } catch (e: Exception) {
                // ignore
            }
        }
        backgroundServers.clear()

        for (process in activeProcesses.values) {
            try {
                process.destroyForcibly()
            } catch (e: Exception) {
                // ignore
            }
        }
        activeProcesses.clear()

        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val mChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = mChannel
        mChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "executeCommand" -> {
                    val command = call.argument<String>("command")
                    val sessionId = call.argument<String>("sessionId")
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 10000

                    if (command != null && sessionId != null) {
                        thread {
                            var process: Process? = null
                            try {
                                val homeDir = java.io.File(filesDir, "home")
                                if (!homeDir.exists()) {
                                    homeDir.mkdirs()
                                }
                                val usrDir = java.io.File(filesDir, "usr")
                                val binDir = java.io.File(filesDir, "usr/bin")
                                val tmpDir = java.io.File(filesDir, "tmp")
                                val usrTmpDir = java.io.File(filesDir, "usr/tmp")
                                val projectsDir = java.io.File(homeDir, "projects")
                                val cacheDir = java.io.File(homeDir, "cache")
                                val configDir = java.io.File(homeDir, "config")
                                listOf(usrDir, binDir, tmpDir, usrTmpDir, projectsDir, cacheDir, configDir).forEach {
                                    if (!it.exists()) {
                                        it.mkdirs()
                                    }
                                }

                                val pb = ProcessBuilder("/system/bin/sh", "-c", command)
                                pb.directory(homeDir)

                                val env = pb.environment()
                                env["HOME"] = homeDir.absolutePath
                                env["TERMODE_HOME"] = homeDir.absolutePath
                                env["TERMODE_USR"] = usrDir.absolutePath
                                env["TERMODE_PREFIX"] = usrDir.absolutePath
                                env["TERMODE_BIN"] = binDir.absolutePath
                                env["TERMODE_WORKSPACES"] = projectsDir.absolutePath
                                env["TERMODE_TMPDIR"] = usrTmpDir.absolutePath
                                env["TERMODE_CACHE"] = cacheDir.absolutePath
                                env["TERMODE_CONFIG"] = configDir.absolutePath
                                env["TERMODE_PREFERRED_CWD"] = homeDir.absolutePath
                                env["TMPDIR"] = tmpDir.absolutePath
                                env["OPENSSL_CONF"] = "/dev/null"
                                env["LD_LIBRARY_PATH"] = "${java.io.File(usrDir, "lib").absolutePath}:${applicationInfo.nativeLibraryDir}"
                                env["PYTHONHOME"] = usrDir.absolutePath
                                env["PYTHONUSERBASE"] = java.io.File(homeDir, ".local").absolutePath
                                env["PYTHONPATH"] = "${java.io.File(usrDir, "lib/python3.14").absolutePath}:${java.io.File(homeDir, ".local/lib/python3.14/site-packages").absolutePath}"
                                env["PATH"] = "${binDir.absolutePath}:/system/bin:/system/xbin:/vendor/bin:/product/bin"
                                env["TERM"] = "xterm-256color"

                                process = pb.start()
                                activeProcesses[sessionId] = process

                                var stdout = ""
                                var stderr = ""
                                val maxOutputSize = 50000 // 50KB output protection limit

                                // Stdout reader thread
                                val stdoutThread = thread {
                                    try {
                                        val reader = BufferedReader(InputStreamReader(process.inputStream))
                                        val builder = StringBuilder()
                                        var line: String?
                                        while (reader.readLine().also { line = it } != null) {
                                            if (builder.length + line!!.length + 1 > maxOutputSize) {
                                                builder.append("\n[Output truncated: exceeded limit of ")
                                                       .append(maxOutputSize)
                                                       .append(" characters]\n")
                                                break
                                            }
                                            builder.append(line).append("\n")
                                        }
                                        stdout = builder.toString()
                                    } catch (e: Exception) {
                                        stdout = "Error reading stdout: ${e.message}"
                                    }
                                }

                                // Stderr reader thread
                                val stderrThread = thread {
                                    try {
                                        val reader = BufferedReader(InputStreamReader(process.errorStream))
                                        val builder = StringBuilder()
                                        var line: String?
                                        while (reader.readLine().also { line = it } != null) {
                                            if (builder.length + line!!.length + 1 > maxOutputSize) {
                                                builder.append("\n[Error output truncated: exceeded limit of ")
                                                       .append(maxOutputSize)
                                                       .append(" characters]\n")
                                                break
                                            }
                                            builder.append(line).append("\n")
                                        }
                                        stderr = builder.toString()
                                    } catch (e: Exception) {
                                        stderr = "Error reading stderr: ${e.message}"
                                    }
                                }

                                // Wait for process termination with timeout
                                val finished = process.waitFor(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
                                activeProcesses.remove(sessionId)

                                if (!finished) {
                                    process.destroyForcibly()
                                    stdoutThread.interrupt()
                                    stderrThread.interrupt()

                                    Handler(Looper.getMainLooper()).post {
                                        result.error("TIMEOUT", "Command timed out after $timeoutMs ms", null)
                                    }
                                } else {
                                    stdoutThread.join(500)
                                    stderrThread.join(500)

                                    val exitCode = process.exitValue()
                                    val response = mapOf(
                                        "stdout" to stdout,
                                        "stderr" to stderr,
                                        "exitCode" to exitCode
                                    )

                                    Handler(Looper.getMainLooper()).post {
                                        result.success(response)
                                    }
                                }
                            } catch (e: Exception) {
                                if (process != null) {
                                    activeProcesses.remove(sessionId)
                                }
                                Handler(Looper.getMainLooper()).post {
                                    result.error("EXECUTION_ERROR", e.message, null)
                                }
                            }
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "Command or sessionId was null", null)
                    }
                }
                "cancelCommand" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId != null) {
                        val process = activeProcesses[sessionId]
                        if (process != null) {
                            process.destroyForcibly()
                            activeProcesses.remove(sessionId)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                    }
                }
                "getDiagnostics" -> {
                    thread {
                        try {
                            val userDir = System.getProperty("user.dir") ?: ""
                            val pathEnv = System.getenv("PATH") ?: ""
                            val uid = android.os.Process.myUid()

                            val runtimeHome = java.io.File(filesDir, "home").absolutePath
                            val binDir = java.io.File(filesDir, "usr/bin").absolutePath
                            val runtimePath = "$binDir:/system/bin:/system/xbin:/vendor/bin:/product/bin"

                            val pathsToCheck = listOf(
                                "/system",
                                "/system/bin",
                                "/system/bin/sh",
                                "/system/bin/toybox",
                                "/system/bin/ls"
                            )
                            val fileChecks = pathsToCheck.map { path ->
                                val file = java.io.File(path)
                                mapOf(
                                    "path" to path,
                                    "exists" to file.exists(),
                                    "canRead" to file.canRead(),
                                    "canExecute" to file.canExecute()
                                )
                            }

                            // Run test command
                            var testOk = false
                            var testOutput = ""
                            try {
                                val proc = ProcessBuilder("/system/bin/sh", "-c", "echo shell-ok").start()
                                val reader = BufferedReader(InputStreamReader(proc.inputStream))
                                val output = reader.readLine()?.trim() ?: ""
                                val finished = proc.waitFor(2, TimeUnit.SECONDS)
                                testOk = finished && proc.exitValue() == 0 && output == "shell-ok"
                                testOutput = if (testOk) "shell-ok" else "failed (exit: ${proc.exitValue()}, out: '$output')"
                            } catch (e: Exception) {
                                testOutput = "error: ${e.message}"
                            }

                            val response = mapOf(
                                "userDir" to userDir,
                                "cwd" to userDir,
                                "pid" to android.os.Process.myPid(),
                                "abi" to android.os.Build.SUPPORTED_ABIS.firstOrNull().orEmpty(),
                                "pathEnv" to pathEnv,
                                "uid" to uid,
                                "fileChecks" to fileChecks,
                                "testOutput" to testOutput,
                                "runtimeHome" to runtimeHome,
                                "runtimePath" to runtimePath,
                                "nativeLibraryDir" to applicationInfo.nativeLibraryDir
                            )

                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("DIAGNOSTICS_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "getExecutablePaths" -> {
                    val nativeLibraryDir = applicationInfo.nativeLibraryDir
                    val gitExecutable = java.io.File(nativeLibraryDir, "libtermode_git_exec.so")
                    val nodeExecutable = java.io.File(nativeLibraryDir, "libtermode_node_exec.so")
                    val pythonExecutable = java.io.File(nativeLibraryDir, "libtermode_python_exec.so")
                    val bashExecutable = java.io.File(nativeLibraryDir, "libtermode_bash_exec.so")
                    val curlExecutable = java.io.File(nativeLibraryDir, "libtermode_curl_exec.so")
                    val jqExecutable = java.io.File(nativeLibraryDir, "libtermode_jq_exec.so")
                    val rgExecutable = java.io.File(nativeLibraryDir, "libtermode_rg_exec.so")
                    val sqlite3Executable = java.io.File(nativeLibraryDir, "libtermode_sqlite3_exec.so")
                    val sshExecutable = java.io.File(nativeLibraryDir, "libtermode_ssh_exec.so")
                    val scpExecutable = java.io.File(nativeLibraryDir, "libtermode_scp_exec.so")
                    val sftpExecutable = java.io.File(nativeLibraryDir, "libtermode_sftp_exec.so")
                    val sshKeygenExecutable = java.io.File(nativeLibraryDir, "libtermode_ssh_keygen_exec.so")
                    val sshKeyscanExecutable = java.io.File(nativeLibraryDir, "libtermode_ssh_keyscan_exec.so")
                    val sshAgentExecutable = java.io.File(nativeLibraryDir, "libtermode_ssh_agent_exec.so")
                    val sshAddExecutable = java.io.File(nativeLibraryDir, "libtermode_ssh_add_exec.so")
                    val nanoExecutable = java.io.File(nativeLibraryDir, "libtermode_nano_exec.so")
                    val vimExecutable = java.io.File(nativeLibraryDir, "libtermode_vim_exec.so")
                    val tmuxExecutable = java.io.File(nativeLibraryDir, "libtermode_tmux_exec.so")
                    result.success(
                        mapOf(
                            "nativeLibraryDir" to nativeLibraryDir,
                            "gitExecutable" to gitExecutable.absolutePath,
                            "gitExecutableExists" to gitExecutable.isFile,
                            "gitExecutableCanExecute" to gitExecutable.canExecute(),
                            "nodeExecutable" to nodeExecutable.absolutePath,
                            "nodeExecutableExists" to nodeExecutable.isFile,
                            "nodeExecutableCanExecute" to nodeExecutable.canExecute(),
                            "pythonExecutable" to pythonExecutable.absolutePath,
                            "pythonExecutableExists" to pythonExecutable.isFile,
                            "pythonExecutableCanExecute" to pythonExecutable.canExecute(),
                            "bashExecutable" to bashExecutable.absolutePath,
                            "bashExecutableExists" to bashExecutable.isFile,
                            "bashExecutableCanExecute" to bashExecutable.canExecute(),
                            "curlExecutable" to curlExecutable.absolutePath,
                            "curlExecutableExists" to curlExecutable.isFile,
                            "curlExecutableCanExecute" to curlExecutable.canExecute(),
                            "jqExecutable" to jqExecutable.absolutePath,
                            "jqExecutableExists" to jqExecutable.isFile,
                            "jqExecutableCanExecute" to jqExecutable.canExecute(),
                            "rgExecutable" to rgExecutable.absolutePath,
                            "rgExecutableExists" to rgExecutable.isFile,
                            "rgExecutableCanExecute" to rgExecutable.canExecute(),
                            "sqlite3Executable" to sqlite3Executable.absolutePath,
                            "sqlite3ExecutableExists" to sqlite3Executable.isFile,
                            "sqlite3ExecutableCanExecute" to sqlite3Executable.canExecute(),
                            "sshExecutable" to sshExecutable.absolutePath,
                            "sshExecutableExists" to sshExecutable.isFile,
                            "sshExecutableCanExecute" to sshExecutable.canExecute(),
                            "scpExecutable" to scpExecutable.absolutePath,
                            "scpExecutableExists" to scpExecutable.isFile,
                            "scpExecutableCanExecute" to scpExecutable.canExecute(),
                            "sftpExecutable" to sftpExecutable.absolutePath,
                            "sftpExecutableExists" to sftpExecutable.isFile,
                            "sftpExecutableCanExecute" to sftpExecutable.canExecute(),
                            "sshKeygenExecutable" to sshKeygenExecutable.absolutePath,
                            "sshKeygenExecutableExists" to sshKeygenExecutable.isFile,
                            "sshKeygenExecutableCanExecute" to sshKeygenExecutable.canExecute(),
                            "sshKeyscanExecutable" to sshKeyscanExecutable.absolutePath,
                            "sshKeyscanExecutableExists" to sshKeyscanExecutable.isFile,
                            "sshKeyscanExecutableCanExecute" to sshKeyscanExecutable.canExecute(),
                            "sshAgentExecutable" to sshAgentExecutable.absolutePath,
                            "sshAgentExecutableExists" to sshAgentExecutable.isFile,
                            "sshAgentExecutableCanExecute" to sshAgentExecutable.canExecute(),
                            "sshAddExecutable" to sshAddExecutable.absolutePath,
                            "sshAddExecutableExists" to sshAddExecutable.isFile,
                            "sshAddExecutableCanExecute" to sshAddExecutable.canExecute(),
                            "nanoExecutable" to nanoExecutable.absolutePath,
                            "nanoExecutableExists" to nanoExecutable.isFile,
                            "nanoExecutableCanExecute" to nanoExecutable.canExecute(),
                            "vimExecutable" to vimExecutable.absolutePath,
                            "vimExecutableExists" to vimExecutable.isFile,
                            "vimExecutableCanExecute" to vimExecutable.canExecute(),
                            "tmuxExecutable" to tmuxExecutable.absolutePath,
                            "tmuxExecutableExists" to tmuxExecutable.isFile,
                            "tmuxExecutableCanExecute" to tmuxExecutable.canExecute()
                        )
                    )
                }
                "executeBundledGit" -> {
                    val arguments = call.argument<List<String>>("arguments") ?: emptyList()
                    val networkSubcommands = setOf("clone", "fetch", "pull", "push", "remote", "submodule")
                    val allowedLocalSubcommands = setOf(
                        "--version", "-v", "--help", "-h", "help",
                        "init", "status", "add", "commit", "log", "diff",
                        "branch", "checkout", "switch", "config", "reset",
                        "show", "rm", "mv", "restore", "clean", "tag", "merge", "stash",
                        "rebase", "cherry-pick", "revert", "merge-base", "reflog",
                        "blame", "grep", "apply", "format-patch", "describe",
                        // Plumbing commands for git transport and low-level workflows
                        "index-pack", "pack-objects", "unpack-objects", "rev-parse",
                        "cat-file", "hash-object", "write-tree", "commit-tree", "read-tree",
                        "update-ref", "symbolic-ref", "ls-files", "ls-tree", "for-each-ref",
                        "mktree", "var", "check-ref-format", "rev-list", "diff-index", "diff-tree",
                        "checkout-index"
                    )

                    val optionsWithArg = setOf("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path")
                    var idx = 0
                    var effectiveFirst = "--version"
                    while (idx < arguments.size) {
                        val arg = arguments[idx]
                        if (optionsWithArg.contains(arg)) {
                            idx += 2
                            continue
                        }
                        if (arg.startsWith("-")) {
                            idx += 1
                            continue
                        }
                        effectiveFirst = arg
                        break
                    }

                    if (networkSubcommands.contains(effectiveFirst)) {
                        result.error(
                            "DEFERRED_REMOTE_FEATURE",
                            "Remote Git network operations ($effectiveFirst) are orchestrated via Termode Git Remote Transport.",
                            null
                        )
                        return@setMethodCallHandler
                    }

                    if (!allowedLocalSubcommands.contains(effectiveFirst)) {
                        result.error(
                            "UNSUPPORTED_GIT_COMMAND",
                            "Termode supports local and plumbing Git operations. Subcommand '$effectiveFirst' is not permitted.",
                            null
                        )
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val gitExecutable = java.io.File(
                                applicationInfo.nativeLibraryDir,
                                "libtermode_git_exec.so"
                            ).canonicalFile
                            if (!gitExecutable.isFile) {
                                throw java.io.FileNotFoundException(
                                    "Bundled Git executable is missing: ${gitExecutable.absolutePath}"
                                )
                            }

                            val filesRoot = filesDir.canonicalFile
                            val homeDir = java.io.File(filesDir, "home").apply { mkdirs() }.canonicalFile
                            val tmpDir = java.io.File(filesDir, "tmp").apply { mkdirs() }.canonicalFile
                            val usrDir = java.io.File(filesDir, "usr").apply { mkdirs() }.canonicalFile
                            val usrTmpDir = java.io.File(usrDir, "tmp").apply { mkdirs() }.canonicalFile
                            val configDir = java.io.File(homeDir, "config").apply { mkdirs() }.canonicalFile
                            val templateDir = java.io.File(usrDir, "share/git-core/templates").apply {
                                mkdirs()
                            }.canonicalFile
                            val requestedWorkingDir = call.argument<String>("workingDirectory")
                            val workingDir = if (requestedWorkingDir.isNullOrBlank()) {
                                homeDir
                            } else {
                                val candidate = if (requestedWorkingDir.startsWith("/home")) {
                                    java.io.File(filesDir, requestedWorkingDir.removePrefix("/")).canonicalFile
                                } else if (requestedWorkingDir.startsWith(filesRoot.path)) {
                                    java.io.File(requestedWorkingDir).canonicalFile
                                } else if (requestedWorkingDir.startsWith("/")) {
                                    java.io.File(requestedWorkingDir).canonicalFile
                                } else {
                                    java.io.File(homeDir, requestedWorkingDir).canonicalFile
                                }
                                val insideFiles = candidate.path == filesRoot.path ||
                                    candidate.path.startsWith(filesRoot.path + java.io.File.separator)
                                if (!insideFiles || !candidate.isDirectory) {
                                    throw SecurityException("Git working directory is outside Termode app storage: ${candidate.path}")
                                }
                                candidate
                            }

                            val stdinText = call.argument<String>("stdin")
                            val stdinBytes = call.argument<ByteArray>("stdinBytes")
                            val binaryOutput = call.argument<Boolean>("binaryOutput") ?: false

                            val command = mutableListOf(gitExecutable.absolutePath)
                            if (!arguments.contains("-C")) {
                                command.add("-C")
                                command.add(workingDir.canonicalPath)
                            }
                            command.addAll(arguments)
                            val process = ProcessBuilder(command).apply {
                                directory(workingDir)
                                environment().apply {
                                    put("HOME", homeDir.absolutePath)
                                    put("TERMODE_HOME", homeDir.absolutePath)
                                    put("TERMODE_USR", usrDir.absolutePath)
                                    put("TERMODE_PREFIX", usrDir.absolutePath)
                                    put("TERMODE_BIN", java.io.File(usrDir, "bin").absolutePath)
                                    put("TERMODE_TMPDIR", usrTmpDir.absolutePath)
                                    put("TERMODE_CONFIG", configDir.absolutePath)
                                    put("TMPDIR", tmpDir.absolutePath)
                                    put("XDG_CONFIG_HOME", configDir.absolutePath)
                                    put("GIT_CONFIG_NOSYSTEM", "1")
                                    put("GIT_TEMPLATE_DIR", templateDir.absolutePath)
                                    put("GIT_DISCOVERY_ACROSS_FILESYSTEM", "1")
                                    put("PWD", workingDir.canonicalPath)
                                    put(
                                        "PATH",
                                        "${java.io.File(usrDir, "bin").absolutePath}:" +
                                            "/system/bin:/system/xbin:/vendor/bin:/product/bin"
                                    )
                                }
                            }.start()

                            if (stdinBytes != null) {
                                process.outputStream.write(stdinBytes)
                                process.outputStream.flush()
                                process.outputStream.close()
                            } else if (stdinText != null) {
                                process.outputStream.write(stdinText.toByteArray(Charsets.UTF_8))
                                process.outputStream.flush()
                                process.outputStream.close()
                            } else {
                                process.outputStream.close()
                            }

                            val stdoutBytes = if (binaryOutput) process.inputStream.readBytes() else null
                            val stdout = if (!binaryOutput) process.inputStream.bufferedReader().readText().trimEnd() else ""
                            val stderrText = process.errorStream.bufferedReader().readText().trimEnd()
                            val finished = process.waitFor(20, TimeUnit.SECONDS)
                            if (!finished) {
                                process.destroyForcibly()
                                throw java.util.concurrent.TimeoutException("Git command timed out")
                            }
                            Handler(Looper.getMainLooper()).post {
                                val resultMap = mutableMapOf<String, Any>(
                                    "stdout" to stdout,
                                    "stderr" to stderrText,
                                    "exitCode" to process.exitValue(),
                                    "executablePath" to gitExecutable.absolutePath,
                                    "workingDirectory" to workingDir.absolutePath
                                )
                                if (stdoutBytes != null) {
                                    resultMap["stdoutBytes"] = stdoutBytes
                                }
                                result.success(resultMap)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("GIT_EXECUTION_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "executeBundledNode" -> {
                    val arguments = call.argument<List<String>>("arguments") ?: emptyList()
                    val timeoutMs = (call.argument<Int>("timeoutMs") ?: 15000).toLong()
                    thread {
                        try {
                            val nodeExecutable = java.io.File(
                                applicationInfo.nativeLibraryDir,
                                "libtermode_node_exec.so"
                            ).canonicalFile
                            if (!nodeExecutable.isFile) {
                                throw java.io.FileNotFoundException(
                                    "Bundled Node executable is missing: ${nodeExecutable.absolutePath}"
                                )
                            }

                            val filesRoot = filesDir.canonicalFile
                            val homeDir = java.io.File(filesDir, "home").apply { mkdirs() }.canonicalFile
                            val tmpDir = java.io.File(filesDir, "tmp").apply { mkdirs() }.canonicalFile
                            val usrDir = java.io.File(filesDir, "usr").apply { mkdirs() }.canonicalFile
                            val usrTmpDir = java.io.File(usrDir, "tmp").apply { mkdirs() }.canonicalFile
                            val configDir = java.io.File(homeDir, "config").apply { mkdirs() }.canonicalFile
                            val requestedWorkingDir = call.argument<String>("workingDirectory")
                            val workingDir = if (requestedWorkingDir.isNullOrBlank()) {
                                homeDir
                            } else {
                                val candidate = java.io.File(requestedWorkingDir).canonicalFile
                                val insideFiles = candidate.path == filesRoot.path ||
                                    candidate.path.startsWith(filesRoot.path + java.io.File.separator)
                                if (!insideFiles || !candidate.isDirectory) {
                                    throw SecurityException("Node working directory is outside Termode app storage")
                                }
                                candidate
                            }

                            val nodeModulesLocal = java.io.File(workingDir, "node_modules").absolutePath
                            val nodeModulesHome = java.io.File(homeDir, "node_modules").absolutePath
                            val nodeModulesGlobal = java.io.File(usrDir, "lib/node_modules").absolutePath
                            val nodeModulesNpmGlobal = java.io.File(homeDir, ".npm-global/lib/node_modules").absolutePath
                            val nodePath = "$nodeModulesLocal:$nodeModulesHome:$nodeModulesGlobal:$nodeModulesNpmGlobal"

                            val npmGlobalBin = java.io.File(homeDir, ".npm-global/bin").absolutePath
                            val localNodeBin = java.io.File(workingDir, "node_modules/.bin").absolutePath
                            val binPath = java.io.File(usrDir, "bin").absolutePath

                            val command = mutableListOf(nodeExecutable.absolutePath)
                            command.addAll(arguments)
                            val process = ProcessBuilder(command).apply {
                                directory(workingDir)
                                environment().apply {
                                    put("HOME", homeDir.absolutePath)
                                    put("TERMODE_HOME", homeDir.absolutePath)
                                    put("TERMODE_USR", usrDir.absolutePath)
                                    put("TERMODE_PREFIX", usrDir.absolutePath)
                                    put("TERMODE_BIN", binPath)
                                    put("TERMODE_TMPDIR", usrTmpDir.absolutePath)
                                    put("TERMODE_CONFIG", configDir.absolutePath)
                                    put("TMPDIR", tmpDir.absolutePath)
                                    put("NODE_PATH", nodePath)
                                    put("OPENSSL_CONF", "/dev/null")
                                    put("npm_config_prefix", java.io.File(homeDir, ".npm-global").absolutePath)
                                    put("npm_config_cache", java.io.File(homeDir, ".npm").absolutePath)
                                    put(
                                        "LD_LIBRARY_PATH",
                                        "${java.io.File(usrDir, "lib").absolutePath}:${applicationInfo.nativeLibraryDir}"
                                    )
                                    put(
                                        "PATH",
                                        "$localNodeBin:$npmGlobalBin:$binPath:" +
                                            "/system/bin:/system/xbin:/vendor/bin:/product/bin"
                                    )
                                }
                            }.start()

                            val stdoutBuilder = StringBuilder()
                            val stderrBuilder = StringBuilder()

                            val stdoutThread = thread {
                                try {
                                    val reader = process.inputStream.bufferedReader()
                                    var line: String?
                                    while (reader.readLine().also { line = it } != null) {
                                        val nonNullLine = line ?: continue
                                        synchronized(stdoutBuilder) {
                                            if (stdoutBuilder.length < 50000) {
                                                stdoutBuilder.append(nonNullLine).append("\n")
                                            }
                                        }
                                        val portMatch = Regex("""(?:https?://(?:localhost|0\.0\.0\.0|127\.0\.0\.1):|listening on (?:port )?|port[:\s]+)(\d{2,5})""", RegexOption.IGNORE_CASE).find(nonNullLine)
                                        if (portMatch != null) {
                                            val detected = portMatch.groupValues[1].toIntOrNull()
                                            if (detected != null) {
                                                for (srv in backgroundServers.values) {
                                                    if (srv.process == process && srv.detectedPort == null) {
                                                        srv.detectedPort = detected
                                                    }
                                                }
                                            }
                                        }
                                    }
                                } catch (_: Exception) {}
                            }

                            val stderrThread = thread {
                                try {
                                    val reader = process.errorStream.bufferedReader()
                                    var line: String?
                                    while (reader.readLine().also { line = it } != null) {
                                        synchronized(stderrBuilder) {
                                            if (stderrBuilder.length < 50000) {
                                                stderrBuilder.append(line).append("\n")
                                            }
                                        }
                                    }
                                } catch (_: Exception) {}
                            }

                            val isNpmOrNpx = arguments.any { it.contains("npm-cli.js") || it.contains("npx-cli.js") }
                            val isProbeOrEval = arguments.any { it == "--version" || it == "-v" || it == "-e" || it == "--help" || it == "-h" }
                            val waitLimitMs = if (isProbeOrEval || isNpmOrNpx) timeoutMs else 2500L

                            val finished = process.waitFor(waitLimitMs, TimeUnit.MILLISECONDS)

                            val stdoutStr: String
                            val stderrStr: String
                            val exitCode: Int

                            if (finished) {
                                stdoutThread.join(500)
                                stderrThread.join(500)
                                stdoutStr = synchronized(stdoutBuilder) { stdoutBuilder.toString().trimEnd() }
                                stderrStr = synchronized(stderrBuilder) { stderrBuilder.toString().trimEnd() }
                                exitCode = process.exitValue()
                            } else {
                                stdoutStr = synchronized(stdoutBuilder) { stdoutBuilder.toString().trimEnd() }
                                stderrStr = synchronized(stderrBuilder) { stderrBuilder.toString().trimEnd() }
                                if (isProbeOrEval || isNpmOrNpx) {
                                    process.destroyForcibly()
                                    throw java.util.concurrent.TimeoutException(if (isNpmOrNpx) "npm command timed out after ${waitLimitMs}ms" else "Node command timed out after ${timeoutMs}ms")
                                } else {
                                    val srvId = "srv_${System.currentTimeMillis()}"
                                    val pid = getProcessId(process)
                                    val entry = BackgroundServerEntry(
                                        id = srvId,
                                        pid = pid,
                                        command = "node",
                                        arguments = arguments,
                                        workingDirectory = workingDir.absolutePath,
                                        startTime = System.currentTimeMillis(),
                                        process = process,
                                        stdoutBuilder = stdoutBuilder,
                                        stderrBuilder = stderrBuilder,
                                        detectedPort = null
                                    )
                                    val portMatch = Regex("""(?:https?://(?:localhost|0\.0\.0\.0|127\.0\.0\.1):|listening on (?:port )?|port[:\s]+)(\d{2,5})""", RegexOption.IGNORE_CASE).find(stdoutStr)
                                    if (portMatch != null) {
                                        entry.detectedPort = portMatch.groupValues[1].toIntOrNull()
                                    }
                                    backgroundServers[srvId] = entry
                                    activeProcesses[srvId] = process
                                    exitCode = 0
                                    syncForegroundServiceNotification()
                                }
                            }

                            Handler(Looper.getMainLooper()).post {
                                result.success(
                                    mapOf(
                                        "stdout" to (if (stdoutStr.isNotEmpty()) stdoutStr else if (!finished) "Node.js server listening in background" else ""),
                                        "stderr" to stderrStr,
                                        "exitCode" to exitCode,
                                        "executablePath" to nodeExecutable.absolutePath,
                                        "workingDirectory" to workingDir.absolutePath
                                    )
                                )
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("NODE_EXECUTION_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "executeBundledPython" -> {
                    val arguments = call.argument<List<String>>("arguments") ?: emptyList()
                    val timeoutMs = (call.argument<Int>("timeoutMs") ?: 15000).toLong()
                    thread {
                        try {
                            val pythonExecutable = java.io.File(
                                applicationInfo.nativeLibraryDir,
                                "libtermode_python_exec.so"
                            ).canonicalFile
                            if (!pythonExecutable.isFile) {
                                throw java.io.FileNotFoundException(
                                    "Bundled Python executable is missing: ${pythonExecutable.absolutePath}"
                                )
                            }

                            val filesRoot = filesDir.canonicalFile
                            val homeDir = java.io.File(filesDir, "home").apply { mkdirs() }.canonicalFile
                            val tmpDir = java.io.File(filesDir, "tmp").apply { mkdirs() }.canonicalFile
                            val usrDir = java.io.File(filesDir, "usr").apply { mkdirs() }.canonicalFile
                            val usrTmpDir = java.io.File(usrDir, "tmp").apply { mkdirs() }.canonicalFile
                            val configDir = java.io.File(homeDir, "config").apply { mkdirs() }.canonicalFile
                            val localBin = java.io.File(homeDir, ".local/bin").apply { mkdirs() }.canonicalFile
                            val localLib = java.io.File(homeDir, ".local/lib/python3.14/site-packages").apply { mkdirs() }.canonicalFile
                            val usrLib = java.io.File(usrDir, "lib").apply { mkdirs() }.canonicalFile
                            val usrBin = java.io.File(usrDir, "bin").apply { mkdirs() }.canonicalFile
                            val requestedWorkingDir = call.argument<String>("workingDirectory")
                            val workingDir = if (requestedWorkingDir.isNullOrBlank() || requestedWorkingDir == "app-home") {
                                homeDir
                            } else {
                                val candidate = java.io.File(requestedWorkingDir).canonicalFile
                                val insideFiles = candidate.path == filesRoot.path ||
                                    candidate.path.startsWith(filesRoot.path + java.io.File.separator)
                                if (!insideFiles || !candidate.isDirectory) {
                                    homeDir
                                } else {
                                    candidate
                                }
                            }

                            val pythonPath = "${usrLib.absolutePath}/python3.14:${usrLib.absolutePath}/python3.14/site-packages:${localLib.absolutePath}"
                            val ldLibraryPath = "${usrLib.absolutePath}:${applicationInfo.nativeLibraryDir}"
                            val binPath = "${localBin.absolutePath}:${usrBin.absolutePath}:/system/bin:/system/xbin:/vendor/bin:/product/bin"

                            val command = mutableListOf(pythonExecutable.absolutePath)
                            command.addAll(arguments)
                            val process = ProcessBuilder(command).apply {
                                directory(workingDir)
                                environment().apply {
                                    put("HOME", homeDir.absolutePath)
                                    put("TERMODE_HOME", homeDir.absolutePath)
                                    put("TERMODE_USR", usrDir.absolutePath)
                                    put("TERMODE_PREFIX", usrDir.absolutePath)
                                    put("TERMODE_BIN", usrBin.absolutePath)
                                    put("TERMODE_TMPDIR", usrTmpDir.absolutePath)
                                    put("TERMODE_CONFIG", configDir.absolutePath)
                                    put("TMPDIR", tmpDir.absolutePath)
                                    put("PYTHONHOME", usrDir.absolutePath)
                                    put("PYTHONPATH", pythonPath)
                                    put("PYTHONUSERBASE", java.io.File(homeDir, ".local").absolutePath)
                                    put("OPENSSL_CONF", "/dev/null")
                                    put("SSL_CERT_DIR", "/system/etc/security/cacerts")
                                    put("LD_LIBRARY_PATH", ldLibraryPath)
                                    put("PATH", binPath)
                                }
                            }.start()

                            val stdoutBuilder = StringBuilder()
                            val stderrBuilder = StringBuilder()

                            val stdoutThread = thread {
                                try {
                                    val reader = process.inputStream.bufferedReader()
                                    var line: String?
                                    while (reader.readLine().also { line = it } != null) {
                                        val nonNullLine = line ?: continue
                                        synchronized(stdoutBuilder) {
                                            if (stdoutBuilder.length < 50000) {
                                                stdoutBuilder.append(nonNullLine).append("\n")
                                            }
                                        }
                                        val portMatch = Regex("""(?:https?://(?:localhost|0\.0\.0\.0|127\.0\.0\.1):|listening on (?:port )?|port[:\s]+)(\d{2,5})""", RegexOption.IGNORE_CASE).find(nonNullLine)
                                        if (portMatch != null) {
                                            val detected = portMatch.groupValues[1].toIntOrNull()
                                            if (detected != null) {
                                                for (srv in backgroundServers.values) {
                                                    if (srv.process == process && srv.detectedPort == null) {
                                                        srv.detectedPort = detected
                                                    }
                                                }
                                            }
                                        }
                                    }
                                } catch (_: Exception) {}
                            }

                            val stderrThread = thread {
                                try {
                                    val reader = process.errorStream.bufferedReader()
                                    var line: String?
                                    while (reader.readLine().also { line = it } != null) {
                                        synchronized(stderrBuilder) {
                                            if (stderrBuilder.length < 50000) {
                                                stderrBuilder.append(line).append("\n")
                                            }
                                        }
                                    }
                                } catch (_: Exception) {}
                            }

                            val isServer = arguments.any {
                                it.contains("http.server") || it.contains("flask") || it.contains("uvicorn") || it.contains("runserver") || it.contains("gunicorn")
                            }
                            val waitLimitMs = if (isServer) 2500L else timeoutMs

                            val finished = process.waitFor(waitLimitMs, TimeUnit.MILLISECONDS)

                            val stdoutStr: String
                            val stderrStr: String
                            val exitCode: Int

                            if (finished) {
                                stdoutThread.join(500)
                                stderrThread.join(500)
                                stdoutStr = synchronized(stdoutBuilder) { stdoutBuilder.toString().trimEnd() }
                                stderrStr = synchronized(stderrBuilder) { stderrBuilder.toString().trimEnd() }
                                exitCode = process.exitValue()
                            } else {
                                stdoutStr = synchronized(stdoutBuilder) { stdoutBuilder.toString().trimEnd() }
                                stderrStr = synchronized(stderrBuilder) { stderrBuilder.toString().trimEnd() }
                                val portMatch = Regex("""(?:https?://(?:localhost|0\.0\.0\.0|127\.0\.0\.1):|listening on (?:port )?|port[:\s]+)(\d{2,5})""", RegexOption.IGNORE_CASE).find(stdoutStr)
                                if (isServer || portMatch != null) {
                                    val srvId = "py_srv_${System.currentTimeMillis()}"
                                    val pid = getProcessId(process)
                                    val entry = BackgroundServerEntry(
                                        id = srvId,
                                        pid = pid,
                                        command = "python3",
                                        arguments = arguments,
                                        workingDirectory = workingDir.absolutePath,
                                        startTime = System.currentTimeMillis(),
                                        process = process,
                                        stdoutBuilder = stdoutBuilder,
                                        stderrBuilder = stderrBuilder,
                                        detectedPort = portMatch?.groupValues?.get(1)?.toIntOrNull()
                                    )
                                    backgroundServers[srvId] = entry
                                    activeProcesses[srvId] = process
                                    exitCode = 0
                                    syncForegroundServiceNotification()
                                } else {
                                    process.destroyForcibly()
                                    throw java.util.concurrent.TimeoutException("Python command timed out after ${timeoutMs}ms")
                                }
                            }

                            Handler(Looper.getMainLooper()).post {
                                result.success(
                                    mapOf(
                                        "stdout" to (if (stdoutStr.isNotEmpty()) stdoutStr else if (!finished) "Python server running in background" else ""),
                                        "stderr" to stderrStr,
                                        "exitCode" to exitCode,
                                        "executablePath" to pythonExecutable.absolutePath,
                                        "workingDirectory" to workingDir.absolutePath
                                    )
                                )
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PYTHON_EXECUTION_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "listDevServers" -> {
                    thread {
                        try {
                            val serverList = mutableListOf<Map<String, Any?>>()
                            for (entry in backgroundServers.values) {
                                val isAlive = try {
                                    entry.process.isAlive
                                } catch (e: Exception) {
                                    false
                                }
                                val recentStdout = synchronized(entry.stdoutBuilder) {
                                    val str = entry.stdoutBuilder.toString()
                                    if (str.length > 2000) str.substring(str.length - 2000) else str
                                }
                                val recentStderr = synchronized(entry.stderrBuilder) {
                                    val str = entry.stderrBuilder.toString()
                                    if (str.length > 2000) str.substring(str.length - 2000) else str
                                }
                                serverList.add(
                                    mapOf(
                                        "id" to entry.id,
                                        "pid" to entry.pid,
                                        "command" to entry.command,
                                        "arguments" to entry.arguments,
                                        "workingDirectory" to entry.workingDirectory,
                                        "startTime" to entry.startTime,
                                        "isAlive" to isAlive,
                                        "detectedPort" to entry.detectedPort,
                                        "recentStdout" to recentStdout,
                                        "recentStderr" to recentStderr
                                    )
                                )
                            }
                            Handler(Looper.getMainLooper()).post {
                                result.success(serverList)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("DEV_SERVER_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "stopDevServer" -> {
                    val targetId = call.argument<String>("id")
                    val targetPort = call.argument<Int>("port")
                    val targetPid = call.argument<Int>("pid")
                    val stopAll = call.argument<Boolean>("all") ?: false
                    thread {
                        try {
                            var stoppedCount = 0
                            val targets = mutableListOf<BackgroundServerEntry>()
                            for (entry in backgroundServers.values) {
                                val matches = stopAll ||
                                    (targetId != null && entry.id == targetId) ||
                                    (targetPort != null && entry.detectedPort == targetPort) ||
                                    (targetPid != null && entry.pid == targetPid)
                                if (matches) {
                                    targets.add(entry)
                                }
                            }
                            for (entry in targets) {
                                try {
                                    entry.process.destroy()
                                    entry.process.waitFor(300, TimeUnit.MILLISECONDS)
                                    if (entry.process.isAlive) {
                                        entry.process.destroyForcibly()
                                    }
                                } catch (_: Exception) {
                                    try {
                                        entry.process.destroyForcibly()
                                    } catch (_: Exception) {}
                                }
                                backgroundServers.remove(entry.id)
                                activeProcesses.remove(entry.id)
                                stoppedCount++
                            }
                            syncForegroundServiceNotification()
                            Handler(Looper.getMainLooper()).post {
                                result.success(
                                    mapOf(
                                        "stoppedCount" to stoppedCount,
                                        "success" to true
                                    )
                                )
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("STOP_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "getDevServerLogs" -> {
                    val targetId = call.argument<String>("id")
                    val targetPort = call.argument<Int>("port")
                    thread {
                        try {
                            val entry = backgroundServers.values.firstOrNull {
                                (targetId != null && it.id == targetId) ||
                                (targetPort != null && it.detectedPort == targetPort)
                            }
                            if (entry == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.success(null)
                                }
                                return@thread
                            }
                            val stdout = synchronized(entry.stdoutBuilder) { entry.stdoutBuilder.toString() }
                            val stderr = synchronized(entry.stderrBuilder) { entry.stderrBuilder.toString() }
                            val isAlive = try { entry.process.isAlive } catch (_: Exception) { false }
                            Handler(Looper.getMainLooper()).post {
                                result.success(
                                    mapOf(
                                        "id" to entry.id,
                                        "pid" to entry.pid,
                                        "stdout" to stdout,
                                        "stderr" to stderr,
                                        "isAlive" to isAlive,
                                        "detectedPort" to entry.detectedPort
                                    )
                                )
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("LOGS_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "getEnv" -> {
                    thread {
                        try {
                            val homeDir = java.io.File(filesDir, "home").absolutePath
                            val usrDir = java.io.File(filesDir, "usr").absolutePath
                            val binDir = java.io.File(filesDir, "usr/bin").absolutePath
                            val tmpDir = java.io.File(filesDir, "tmp").absolutePath
                            val pathVal = "$binDir:/system/bin:/system/xbin:/vendor/bin:/product/bin"

                            // Get the actual runtime pwd of a process
                            var pwdVal = ""
                            try {
                                val proc = ProcessBuilder("/system/bin/sh", "-c", "pwd").apply {
                                    directory(java.io.File(homeDir))
                                    environment().apply {
                                        put("HOME", homeDir)
                                        put("PATH", pathVal)
                                    }
                                }.start()
                                val reader = BufferedReader(InputStreamReader(proc.inputStream))
                                pwdVal = reader.readLine()?.trim() ?: ""
                                proc.waitFor()
                            } catch (e: Exception) {
                                pwdVal = "error: ${e.message}"
                            }

                            val response = mapOf(
                                "HOME" to homeDir,
                                "TERMODE_HOME" to homeDir,
                                "TERMODE_USR" to usrDir,
                                "TERMODE_BIN" to binDir,
                                "TERMODE_PREFERRED_CWD" to pwdVal,
                                "TMPDIR" to tmpDir,
                                "PATH" to pathVal,
                                "workingDirectory" to pwdVal
                            )
                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("ENV_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "pickStorageFolder" -> {
                    pendingStorageResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    startActivityForResult(intent, FOLDER_PICKER_REQUEST_CODE)
                }
                "getStorageStatus" -> {
                    val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                    val linkedUriStr = prefs.getString("linked_uri", null)
                    if (linkedUriStr == null) {
                        result.success(null)
                    } else {
                        thread {
                            var displayName: String? = null
                            try {
                                val uri = Uri.parse(linkedUriStr)
                                val docId = DocumentsContract.getTreeDocumentId(uri)
                                val docUri = DocumentsContract.buildDocumentUriUsingTree(uri, docId)
                                val projection = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                                contentResolver.query(docUri, projection, null, null, null)?.use { cursor ->
                                    if (cursor.moveToFirst()) {
                                        displayName = cursor.getString(0)
                                    }
                                }
                                val response = mapOf(
                                    "uri" to linkedUriStr,
                                    "displayName" to displayName
                                )
                                Handler(Looper.getMainLooper()).post {
                                    result.success(response)
                                }
                            } catch (e: SecurityException) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("PERMISSION_REVOKED", "Permission revoked or folder access denied: ${e.message}", null)
                                }
                            } catch (e: Exception) {
                                val response = mapOf(
                                    "uri" to linkedUriStr,
                                    "displayName" to null
                                )
                                Handler(Looper.getMainLooper()).post {
                                    result.success(response)
                                }
                            }
                        }
                    }
                }
                "unlinkStorage" -> {
                    val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                    val linkedUriStr = prefs.getString("linked_uri", null)
                    if (linkedUriStr != null) {
                        try {
                            val uri = Uri.parse(linkedUriStr)
                            val releaseFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                            contentResolver.releasePersistableUriPermission(uri, releaseFlags)
                        } catch (e: Exception) {
                            // ignore
                        }
                        prefs.edit().remove("linked_uri").apply()
                    }
                    result.success(null)
                }
                "listStorageFiles" -> {
                    thread {
                        try {
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            val linkedUriStr = prefs.getString("linked_uri", null)
                            if (linkedUriStr == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("NOT_LINKED", "No linked storage folder", null)
                                }
                                return@thread
                            }
                            
                            val directoryUri = Uri.parse(linkedUriStr)
                            val fileList = mutableListOf<String>()
                            val docId = DocumentsContract.getTreeDocumentId(directoryUri)
                            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(directoryUri, docId)
                            
                            contentResolver.query(
                                childrenUri,
                                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                                null, null, null
                            )?.use { cursor ->
                                val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                                while (cursor.moveToNext()) {
                                    if (nameIndex != -1) {
                                        fileList.add(cursor.getString(nameIndex))
                                    }
                                }
                            }
                            
                            Handler(Looper.getMainLooper()).post {
                                result.success(fileList)
                            }
                        } catch (e: SecurityException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PERMISSION_REVOKED", e.message, null)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("QUERY_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "readStorageFile" -> {
                    val filename = call.argument<String>("filename")
                    if (filename == null) {
                        result.error("INVALID_ARGUMENTS", "Filename was null", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            val linkedUriStr = prefs.getString("linked_uri", null)
                            if (linkedUriStr == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("NOT_LINKED", "No linked storage folder", null)
                                }
                                return@thread
                            }
                            
                            val directoryUri = Uri.parse(linkedUriStr)
                            val childUri = findChildUri(directoryUri, filename)
                            if (childUri == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("FILE_NOT_FOUND", "File not found: $filename", null)
                                }
                                return@thread
                            }
                            
                            val text = contentResolver.openInputStream(childUri)?.use { inputStream ->
                                inputStream.bufferedReader().use { it.readText() }
                            }
                            
                            Handler(Looper.getMainLooper()).post {
                                result.success(text)
                            }
                        } catch (e: SecurityException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PERMISSION_REVOKED", e.message, null)
                            }
                        } catch (e: java.io.FileNotFoundException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("FILE_NOT_FOUND", e.message, null)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("READ_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "writeStorageFile" -> {
                    val filename = call.argument<String>("filename")
                    val content = call.argument<String>("content")
                    if (filename == null || content == null) {
                        result.error("INVALID_ARGUMENTS", "Filename or content was null", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            val linkedUriStr = prefs.getString("linked_uri", null)
                            if (linkedUriStr == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("NOT_LINKED", "No linked storage folder", null)
                                }
                                return@thread
                            }
                            
                            val directoryUri = Uri.parse(linkedUriStr)
                            var childUri = findChildUri(directoryUri, filename)
                            if (childUri == null) {
                                val docId = DocumentsContract.getTreeDocumentId(directoryUri)
                                val parentUri = DocumentsContract.buildDocumentUriUsingTree(directoryUri, docId)
                                val mimeType = "text/plain"
                                val newUri = DocumentsContract.createDocument(contentResolver, parentUri, mimeType, filename)
                                if (newUri != null) {
                                    childUri = newUri
                                }
                            }
                            
                            if (childUri != null) {
                                contentResolver.openOutputStream(childUri, "w")?.use { outputStream ->
                                    outputStream.bufferedWriter().use { it.write(content) }
                                }
                                Handler(Looper.getMainLooper()).post {
                                    result.success(true)
                                }
                            } else {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("WRITE_ERROR", "Could not resolve or create child file", null)
                                }
                            }
                        } catch (e: SecurityException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PERMISSION_REVOKED", e.message, null)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "deleteStorageFile" -> {
                    val filename = call.argument<String>("filename")
                    if (filename == null) {
                        result.error("INVALID_ARGUMENTS", "Filename was null", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            val linkedUriStr = prefs.getString("linked_uri", null)
                            if (linkedUriStr == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("NOT_LINKED", "No linked storage folder", null)
                                }
                                return@thread
                            }
                            val directoryUri = Uri.parse(linkedUriStr)
                            val childUri = findChildUri(directoryUri, filename)
                            if (childUri == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("FILE_NOT_FOUND", "File not found: $filename", null)
                                }
                                return@thread
                            }
                            
                            if (supportsDelete(childUri)) {
                                val deleted = DocumentsContract.deleteDocument(contentResolver, childUri)
                                Handler(Looper.getMainLooper()).post {
                                    result.success(deleted)
                                }
                            } else {
                                Handler(Looper.getMainLooper()).post {
                                    result.success(false)
                                }
                            }
                        } catch (e: SecurityException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PERMISSION_REVOKED", e.message, null)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("DELETE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "supportsDelete" -> {
                    val filename = call.argument<String>("filename")
                    if (filename == null) {
                        result.error("INVALID_ARGUMENTS", "Filename was null", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            val linkedUriStr = prefs.getString("linked_uri", null)
                            if (linkedUriStr == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("NOT_LINKED", "No linked storage folder", null)
                                }
                                return@thread
                            }
                            val directoryUri = Uri.parse(linkedUriStr)
                            val childUri = findChildUri(directoryUri, filename)
                            if (childUri == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("FILE_NOT_FOUND", "File not found: $filename", null)
                                }
                                return@thread
                            }
                            val canDelete = supportsDelete(childUri)
                            Handler(Looper.getMainLooper()).post {
                                result.success(canDelete)
                            }
                        } catch (e: SecurityException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PERMISSION_REVOKED", e.message, null)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("ERROR", e.message, null)
                            }
                        }
                    }
                }
                "createStorageDirectory" -> {
                    val folderName = call.argument<String>("folderName")
                    if (folderName == null) {
                        result.error("INVALID_ARGUMENTS", "FolderName was null", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val prefs = getSharedPreferences("termode_storage", Context.MODE_PRIVATE)
                            val linkedUriStr = prefs.getString("linked_uri", null)
                            if (linkedUriStr == null) {
                                Handler(Looper.getMainLooper()).post {
                                    result.error("NOT_LINKED", "No linked storage folder", null)
                                }
                                return@thread
                            }
                            val directoryUri = Uri.parse(linkedUriStr)
                            val docId = DocumentsContract.getTreeDocumentId(directoryUri)
                            val parentUri = DocumentsContract.buildDocumentUriUsingTree(directoryUri, docId)
                            val mimeType = DocumentsContract.Document.MIME_TYPE_DIR
                            val newDocId = DocumentsContract.createDocument(contentResolver, parentUri, mimeType, folderName)
                            Handler(Looper.getMainLooper()).post {
                                result.success(newDocId != null)
                            }
                        } catch (e: SecurityException) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PERMISSION_REVOKED", e.message, null)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("MKDIR_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "nativeTool" -> {
                    val command = call.argument<String>("command") ?: ""
                    val args = call.argument<String>("args") ?: ""
                    thread {
                        try {
                            val response: Map<String, Any?> = when (command) {
                                "info" -> mapOf(
                                    "ok" to true,
                                    "abi" to nativeToolAbi(),
                                    "pid" to nativeToolPid(),
                                    "cwd" to nativeToolCwd()
                                )
                                "echo" -> mapOf("ok" to true, "value" to nativeToolEcho(args))
                                "cwd" -> mapOf("ok" to true, "value" to nativeToolCwd())
                                "pid" -> mapOf("ok" to true, "value" to nativeToolPid())
                                "abi" -> mapOf("ok" to true, "value" to nativeToolAbi())
                                "hash" -> mapOf(
                                    "ok" to true,
                                    "value" to nativeToolHash(args),
                                    "hashType" to "SHA-256"
                                )
                                "time" -> mapOf("ok" to true, "value" to nativeToolTime())
                                "env" -> mapOf("ok" to true, "env" to nativeToolEnvSummary())
                                "doctor" -> mapOf(
                                    "ok" to true,
                                    "abi" to nativeToolAbi(),
                                    "cwd" to nativeToolCwd(),
                                    "echoOk" to (nativeToolEcho("native-tool-doctor") == "native-tool-doctor"),
                                    "hashOk" to (nativeToolHash("x").length == 64)
                                )
                                else -> mapOf(
                                    "ok" to false,
                                    "error" to "unknown native tool command: $command"
                                )
                            }
                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Throwable) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("NATIVE_TOOL_FAILED", e.message ?: "Native tool failed", null)
                            }
                        }
                    }
                }
                "jsProof" -> {
                    val command = call.argument<String>("command") ?: ""
                    val args = call.argument<String>("args") ?: ""
                    thread {
                        try {
                            val response: Map<String, Any?> = when (command) {
                                "info" -> mapOf(
                                    "ok" to true,
                                    "engine" to "tiny-js-proof",
                                    "mode" to "native bridge",
                                    "node" to false,
                                    "npm" to false,
                                    "shellExecution" to false,
                                    "status" to "PROOF"
                                )
                                "eval" -> {
                                    val raw = jsProofEvalNative(args)
                                    if (raw.startsWith("OK:")) {
                                        mapOf(
                                            "ok" to true,
                                            "result" to raw.removePrefix("OK:"),
                                            "engine" to "tiny-js-proof",
                                            "mode" to "native bridge"
                                        )
                                    } else {
                                        mapOf(
                                            "ok" to false,
                                            "error" to raw.removePrefix("ERR:"),
                                            "engine" to "tiny-js-proof",
                                            "mode" to "native bridge"
                                        )
                                    }
                                }
                                "doctor" -> mapOf(
                                    "ok" to true,
                                    "bridgeOk" to true,
                                    "evaluatorOk" to (jsProofEvalNative("1 + 2") == "OK:3"),
                                    "errorsOk" to jsProofEvalNative("require('fs')").startsWith("ERR:"),
                                    "engine" to "tiny-js-proof",
                                    "mode" to "native bridge"
                                )
                                "limits" -> mapOf(
                                    "ok" to true,
                                    "engine" to "tiny-js-proof",
                                    "mode" to "native bridge",
                                    "maxCodeLength" to 4096,
                                    "maxFileSize" to 32768
                                )
                                else -> mapOf(
                                    "ok" to false,
                                    "error" to "unknown js proof command: $command",
                                    "engine" to "tiny-js-proof",
                                    "mode" to "native bridge"
                                )
                            }
                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Throwable) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("JS_PROOF_FAILED", e.message ?: "JS proof failed", null)
                            }
                        }
                    }
                }
                "quickJs" -> {
                    val command = call.argument<String>("command") ?: ""
                    thread {
                        try {
                            val base = mapOf(
                                "engine" to "QuickJS",
                                "mode" to "native embedded engine",
                                "limited" to true,
                                "node" to false,
                                "npm" to false,
                                "filesystem" to false,
                                "network" to false,
                                "timeout" to false
                            )
                            val response: Map<String, Any?> = when (command) {
                                "info" -> base + mapOf(
                                    "ok" to true,
                                    "status" to "UNAVAILABLE",
                                    "error" to "QuickJS source is not integrated in this build."
                                )
                                "eval" -> base + mapOf(
                                    "ok" to false,
                                    "status" to "UNAVAILABLE",
                                    "error" to "QuickJS engine is not integrated in this build."
                                )
                                "doctor" -> base + mapOf(
                                    "ok" to true,
                                    "bridgeOk" to true,
                                    "engineOk" to false,
                                    "evalOk" to false,
                                    "errorsOk" to true,
                                    "overall" to "LIMITED"
                                )
                                "limits" -> base + mapOf(
                                    "ok" to true,
                                    "maxCodeLength" to 4096,
                                    "maxFileSize" to 32768,
                                    "maxOutputLength" to 8192
                                )
                                else -> base + mapOf(
                                    "ok" to false,
                                    "error" to "unknown QuickJS command: $command"
                                )
                            }
                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Throwable) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("QUICKJS_FAILED", e.message ?: "QuickJS probe failed", null)
                            }
                        }
                    }
                }
                "duktape" -> {
                    val command = call.argument<String>("command") ?: ""
                    thread {
                        try {
                            val base = mapOf(
                                "engine" to "Duktape",
                                "mode" to "native embedded engine",
                                "limited" to true,
                                "node" to false,
                                "npm" to false,
                                "filesystem" to false,
                                "network" to false,
                                "timeout" to false
                            )
                            val response: Map<String, Any?> = when (command) {
                                "info" -> base + mapOf(
                                    "ok" to true,
                                    "status" to "UNAVAILABLE",
                                    "error" to "Duktape source is not integrated in this build."
                                )
                                "eval" -> base + mapOf(
                                    "ok" to false,
                                    "status" to "UNAVAILABLE",
                                    "error" to "Duktape engine is not integrated in this build."
                                )
                                "doctor" -> base + mapOf(
                                    "ok" to true,
                                    "bridgeOk" to true,
                                    "engineOk" to false,
                                    "evalOk" to false,
                                    "errorsOk" to true,
                                    "overall" to "LIMITED"
                                )
                                "limits" -> base + mapOf(
                                    "ok" to true,
                                    "maxCodeLength" to 4096,
                                    "maxFileSize" to 32768,
                                    "maxOutputLength" to 8192
                                )
                                else -> base + mapOf(
                                    "ok" to false,
                                    "error" to "unknown Duktape command: $command"
                                )
                            }
                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Throwable) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("DUKTAPE_FAILED", e.message ?: "Duktape probe failed", null)
                            }
                        }
                    }
                }
                "bundledRuntimeProof" -> {
                    thread {
                        try {
                            // Call into the bundled native library. No external
                            // process is launched and no files are written.
                            val token = try {
                                nativeProofToken()
                            } catch (e: Throwable) {
                                ""
                            }
                            val echo = try {
                                nativeEchoProof("echo hello")
                            } catch (e: Throwable) {
                                ""
                            }
                            val abi = android.os.Build.SUPPORTED_ABIS.firstOrNull().orEmpty()
                            val pid = android.os.Process.myPid()
                            val cwd = System.getProperty("user.dir") ?: ""
                            val bridgeOk = token == "termode-native-proof-ok"

                            val response = mapOf(
                                "token" to token,
                                "echo" to echo,
                                "abi" to (if (abi.isNotEmpty()) abi else "unknown"),
                                "pid" to pid,
                                "cwd" to cwd,
                                "nativeBridge" to bridgeOk,
                                "apkNativeLayer" to "available"
                            )
                            Handler(Looper.getMainLooper()).post {
                                result.success(response)
                            }
                        } catch (e: Throwable) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PROOF_FAILED", e.message ?: "Native proof failed", null)
                            }
                        }
                    }
                }
                "openUrl" -> {
                    val url = call.argument<String>("url")
                    if (url == null) {
                        result.error("INVALID_ARGUMENTS", "URL was null", null)
                        return@setMethodCallHandler
                    }
                    val parsed = try {
                        Uri.parse(url)
                    } catch (e: Exception) {
                        null
                    }
                    val scheme = parsed?.scheme?.lowercase()
                    if (parsed == null || (scheme != "http" && scheme != "https")) {
                        result.error("UNSAFE_URL", "Only http and https URLs can be opened", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, parsed)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: ActivityNotFoundException) {
                        result.success(false)
                    } catch (e: Exception) {
                        result.error("OPEN_FAILED", e.message ?: "Could not open URL", null)
                    }
                }
                "ptyStart" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    if (ptyProcesses.containsKey(sessionId)) {
                        val existingProcess = ptyProcesses[sessionId]
                        val isAlive = try {
                            existingProcess?.exitValue()
                            false
                        } catch (e: IllegalThreadStateException) {
                            true
                        }
                        if (isAlive) {
                            result.success(false)
                            return@setMethodCallHandler
                        } else {
                            ptyProcesses.remove(sessionId)
                        }
                    }

                    try {
                        val homeDir = java.io.File(filesDir, "home")
                        if (!homeDir.exists()) {
                            homeDir.mkdirs()
                        }
                        val usrDir = java.io.File(filesDir, "usr")
                        val binDir = java.io.File(filesDir, "usr/bin")
                        val tmpDir = java.io.File(filesDir, "tmp")
                        val usrTmpDir = java.io.File(filesDir, "usr/tmp")
                        val projectsDir = java.io.File(homeDir, "projects")
                        val cacheDir = java.io.File(homeDir, "cache")
                        val configDir = java.io.File(homeDir, "config")
                        val etcDir = java.io.File(usrDir, "etc")
                        listOf(usrDir, binDir, tmpDir, usrTmpDir, projectsDir, cacheDir, configDir, etcDir).forEach {
                            if (!it.exists()) {
                                it.mkdirs()
                            }
                        }
                        if (!tmpDir.exists()) {
                            tmpDir.mkdirs()
                        }

                        val pb = ProcessBuilder("/system/bin/sh")
                        pb.directory(homeDir)
                        val env = pb.environment()
                        env["HOME"] = homeDir.absolutePath
                        env["TERMODE_HOME"] = homeDir.absolutePath
                        env["TERMODE_USR"] = usrDir.absolutePath
                        env["TERMODE_PREFIX"] = usrDir.absolutePath
                        env["TERMODE_BIN"] = binDir.absolutePath
                        env["TERMODE_WORKSPACES"] = projectsDir.absolutePath
                        env["TERMODE_TMPDIR"] = usrTmpDir.absolutePath
                        env["TERMODE_CACHE"] = cacheDir.absolutePath
                        env["TERMODE_CONFIG"] = configDir.absolutePath
                        env["TMPDIR"] = tmpDir.absolutePath
                        env["NODE_PATH"] = java.io.File(usrDir, "lib/node_modules").absolutePath
                        env["OPENSSL_CONF"] = "/dev/null"
                        env["npm_config_prefix"] = java.io.File(homeDir, ".npm-global").absolutePath
                        env["npm_config_cache"] = java.io.File(homeDir, ".npm").absolutePath
                        env["PATH"] = "${binDir.absolutePath}:/system/bin:/system/xbin:/vendor/bin:/product/bin"
                        env["TERM"] = "xterm-256color"
                        env["ENV"] = java.io.File(usrDir, "termode-shell-helpers.sh").absolutePath

                        val process = pb.start()
                        ptyProcesses[sessionId] = process

                        // Stdout reader
                        thread {
                            try {
                                val inputStream = process.inputStream
                                val buffer = ByteArray(1024)
                                var bytesRead: Int
                                while (inputStream.read(buffer).also { bytesRead = it } != -1) {
                                    val text = String(buffer, 0, bytesRead, Charsets.UTF_8)
                                    Handler(Looper.getMainLooper()).post {
                                        channel?.invokeMethod("ptyOutput", mapOf("sessionId" to sessionId, "output" to text))
                                    }
                                }
                            } catch (e: Exception) {
                                // ignore
                            }
                        }

                        // Stderr reader
                        thread {
                            try {
                                val errorStream = process.errorStream
                                val buffer = ByteArray(1024)
                                var bytesRead: Int
                                while (errorStream.read(buffer).also { bytesRead = it } != -1) {
                                    val text = String(buffer, 0, bytesRead, Charsets.UTF_8)
                                    Handler(Looper.getMainLooper()).post {
                                        channel?.invokeMethod("ptyOutput", mapOf("sessionId" to sessionId, "output" to text))
                                    }
                                }
                            } catch (e: Exception) {
                                // ignore
                            }
                        }

                        // Exit waiter
                        thread {
                            try {
                                process.waitFor()
                            } catch (e: Exception) {
                                // ignore
                            } finally {
                                ptyProcesses.remove(sessionId)
                                Handler(Looper.getMainLooper()).post {
                                    channel?.invokeMethod("ptyExit", mapOf("sessionId" to sessionId))
                                }
                            }
                        }

                        syncForegroundServiceNotification()
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("PTY_START_FAILED", e.message, null)
                    }
                }
                "ptyStatus" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val process = ptyProcesses[sessionId]
                    if (process != null) {
                        val isAlive = try {
                            process.exitValue()
                            false
                        } catch (e: IllegalThreadStateException) {
                            true
                        }
                        if (isAlive) {
                            val pid = getProcessId(process)
                            result.success(mapOf("running" to true, "pid" to pid))
                        } else {
                            ptyProcesses.remove(sessionId)
                            result.success(mapOf("running" to false, "pid" to -1))
                        }
                    } else {
                        result.success(mapOf("running" to false, "pid" to -1))
                    }
                }
                "ptyStop" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val process = ptyProcesses[sessionId]
                    if (process != null) {
                        process.destroyForcibly()
                        ptyProcesses.remove(sessionId)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "ptySend" -> {
                    val sessionId = call.argument<String>("sessionId")
                    val text = call.argument<String>("text")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    if (text == null) {
                        result.error("INVALID_ARGUMENTS", "Text was null", null)
                        return@setMethodCallHandler
                    }
                    val process = ptyProcesses[sessionId]
                    if (process == null) {
                        result.error("NOT_RUNNING", "No active PTY process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    val isAlive = try {
                        process.exitValue()
                        false
                    } catch (e: IllegalThreadStateException) {
                        true
                    }
                    if (!isAlive) {
                        ptyProcesses.remove(sessionId)
                        result.error("NOT_RUNNING", "PTY process is not running", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val os = process.outputStream
                            os.write((text + "\n").toByteArray(Charsets.UTF_8))
                            os.flush()
                            Handler(Looper.getMainLooper()).post {
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "ptySendCtrlC" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val process = ptyProcesses[sessionId]
                    if (process == null) {
                        result.error("NOT_RUNNING", "No active shell process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    val isAlive = try {
                        process.exitValue()
                        false
                    } catch (e: IllegalThreadStateException) {
                        true
                    }
                    if (!isAlive) {
                        ptyProcesses.remove(sessionId)
                        result.error("NOT_RUNNING", "Shell process is not running", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val os = process.outputStream
                            os.write(3) // ASCII 3 is Ctrl-C (ETX)
                            os.flush()
                            
                            val pid = getProcessId(process)
                            if (pid != -1) {
                                android.os.Process.sendSignal(pid, 2) // Send SIGINT (2)
                            }
                            
                            Handler(Looper.getMainLooper()).post {
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "ptySendCtrlD" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val process = ptyProcesses[sessionId]
                    if (process == null) {
                        result.error("NOT_RUNNING", "No active shell process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    val isAlive = try {
                        process.exitValue()
                        false
                    } catch (e: IllegalThreadStateException) {
                        true
                    }
                    if (!isAlive) {
                        ptyProcesses.remove(sessionId)
                        result.error("NOT_RUNNING", "Shell process is not running", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val os = process.outputStream
                            os.write(4) // ASCII 4 is Ctrl-D (EOF)
                            os.flush()
                            Handler(Looper.getMainLooper()).post {
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "realPtyStart" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    if (realPtyMasterFds.containsKey(sessionId)) {
                        result.success(false)
                        return@setMethodCallHandler
                    }

                    try {
                        val homeDir = java.io.File(filesDir, "home")
                        if (!homeDir.exists()) {
                            homeDir.mkdirs()
                        }
                        val usrDir = java.io.File(filesDir, "usr")
                        val binDir = java.io.File(filesDir, "usr/bin")
                        val tmpDir = java.io.File(filesDir, "tmp")
                        val usrTmpDir = java.io.File(filesDir, "usr/tmp")
                        val projectsDir = java.io.File(homeDir, "projects")
                        val cacheDir = java.io.File(homeDir, "cache")
                        val configDir = java.io.File(homeDir, "config")
                        listOf(usrDir, binDir, tmpDir, usrTmpDir, projectsDir, cacheDir, configDir).forEach {
                            if (!it.exists()) {
                                it.mkdirs()
                            }
                        }
                        val requestedWorkingDir = call.argument<String>("workingDirectory")
                        val workingDir = if (requestedWorkingDir != null) {
                            val candidate = java.io.File(requestedWorkingDir).canonicalFile
                            val homeCanonical = homeDir.canonicalFile
                            if (candidate.exists() && candidate.isDirectory && candidate.path.startsWith(homeCanonical.path)) {
                                candidate
                            } else {
                                homeDir
                            }
                        } else {
                            homeDir
                        }
                        val npmGlobalDir = java.io.File(homeDir, ".npm-global")
                        val npmGlobalBinDir = java.io.File(npmGlobalDir, "bin")
                        val npmGlobalLibDir = java.io.File(npmGlobalDir, "lib/node_modules")
                        if (!npmGlobalBinDir.exists()) npmGlobalBinDir.mkdirs()
                        if (!npmGlobalLibDir.exists()) npmGlobalLibDir.mkdirs()

                        val pythonUserDir = java.io.File(homeDir, ".local")
                        val pythonUserBinDir = java.io.File(pythonUserDir, "bin")
                        val pythonUserLibDir = java.io.File(pythonUserDir, "lib/python3.14/site-packages")
                        if (!pythonUserBinDir.exists()) pythonUserBinDir.mkdirs()
                        if (!pythonUserLibDir.exists()) pythonUserLibDir.mkdirs()

                        val pathEnv = "${binDir.absolutePath}:${npmGlobalBinDir.absolutePath}:${pythonUserBinDir.absolutePath}:/system/bin:/system/xbin:/vendor/bin:/product/bin"

                        val cols = call.argument<Int>("cols") ?: 80
                        val rows = call.argument<Int>("rows") ?: 24

                        val bashExec = java.io.File(applicationInfo.nativeLibraryDir, "libtermode_bash_exec.so")
                        val coreLibsReady = java.io.File(usrDir, "lib/libreadline.so.8").isFile &&
                            java.io.File(usrDir, "lib/libiconv.so").isFile
                        val useBash = bashExec.isFile && bashExec.canExecute() && coreLibsReady
                        val etcDir = java.io.File(usrDir, "etc")
                        if (!etcDir.exists()) etcDir.mkdirs()
                        val bashRcFile = java.io.File(etcDir, "termode-bashrc")
                        if (useBash && !bashRcFile.exists()) {
                            bashRcFile.writeText(
                                """
                                # Termode interactive bash initialization
                                if [ -f "${'$'}TERMODE_USR/termode-shell-helpers.sh" ]; then
                                  . "${'$'}TERMODE_USR/termode-shell-helpers.sh" >/dev/null 2>&1
                                fi
                                __TERMODE_REAL_HOME=""
                                if [ -n "${'$'}HOME" ] && [ -d "${'$'}HOME" ]; then
                                  __TERMODE_REAL_HOME="${'$'}(cd "${'$'}HOME" 2>/dev/null && pwd -P)"
                                fi
                                __termode_prompt_dir() {
                                  local p="${'$'}PWD"
                                  if [ -n "${'$'}HOME" ] && { [ "${'$'}p" = "${'$'}HOME" ] || [ "${'$'}{p#"${'$'}HOME/"}" != "${'$'}p" ]; }; then
                                    printf '~%s' "${'$'}{p#"${'$'}HOME"}"
                                  elif [ -n "${'$'}__TERMODE_REAL_HOME" ] && { [ "${'$'}p" = "${'$'}__TERMODE_REAL_HOME" ] || [ "${'$'}{p#"${'$'}__TERMODE_REAL_HOME/"}" != "${'$'}p" ]; }; then
                                    printf '~%s' "${'$'}{p#"${'$'}__TERMODE_REAL_HOME"}"
                                  else
                                    printf '%s' "${'$'}p"
                                  fi
                                }
                                __termode_osc7() {
                                  printf '\033]7;file://localhost%s\007' "${'$'}PWD"
                                }
                                case ";${'$'}{PROMPT_COMMAND:-};" in
                                  *";__termode_osc7;"*) ;;
                                  *) PROMPT_COMMAND="__termode_osc7${'$'}{PROMPT_COMMAND:+;${'$'}PROMPT_COMMAND}" ;;
                                esac
                                PS1='termode:${'$'}(__termode_prompt_dir) \$ '
                                __termode_has_flag() {
                                  local flag="${'$'}1"; shift
                                  local arg
                                  for arg in "${'$'}@"; do
                                    case "${'$'}arg" in
                                      "${'$'}flag"|"${'$'}flag"*) return 0 ;;
                                    esac
                                  done
                                  return 1
                                }
                                ssh() {
                                  if ! __termode_has_flag -F "${'$'}@" && [ -f "${'$'}TERMODE_USR/etc/ssh/termode_ssh_config" ]; then
                                    command ssh -F "${'$'}TERMODE_USR/etc/ssh/termode_ssh_config" "${'$'}@"
                                  else
                                    command ssh "${'$'}@"
                                  fi
                                }
                                scp() {
                                  local extra=()
                                  if ! __termode_has_flag -S "${'$'}@" && [ -x "${'$'}TERMODE_BIN/ssh" ]; then
                                    extra+=(-S "${'$'}TERMODE_BIN/ssh")
                                  fi
                                  if ! __termode_has_flag -F "${'$'}@" && [ -f "${'$'}TERMODE_USR/etc/ssh/termode_ssh_config" ]; then
                                    extra+=(-F "${'$'}TERMODE_USR/etc/ssh/termode_ssh_config")
                                  fi
                                  command scp "${'$'}{extra[@]}" "${'$'}@"
                                }
                                sftp() {
                                  local extra=()
                                  if ! __termode_has_flag -S "${'$'}@" && [ -x "${'$'}TERMODE_BIN/ssh" ]; then
                                    extra+=(-S "${'$'}TERMODE_BIN/ssh")
                                  fi
                                  if ! __termode_has_flag -F "${'$'}@" && [ -f "${'$'}TERMODE_USR/etc/ssh/termode_ssh_config" ]; then
                                    extra+=(-F "${'$'}TERMODE_USR/etc/ssh/termode_ssh_config")
                                  fi
                                  command sftp "${'$'}{extra[@]}" "${'$'}@"
                                }
                                ssh-add() {
                                  if [ "${'$'}#" -eq 0 ]; then
                                    local keys=() k
                                    for k in "${'$'}HOME/.ssh/id_ed25519" "${'$'}HOME/.ssh/id_ecdsa" "${'$'}HOME/.ssh/id_rsa"; do
                                      [ -f "${'$'}k" ] && keys+=("${'$'}k")
                                    done
                                    if [ "${'$'}{#keys[@]}" -gt 0 ]; then
                                      command ssh-add "${'$'}{keys[@]}"
                                      return ${'$'}?
                                    fi
                                  fi
                                  command ssh-add "${'$'}@"
                                }
                                nano() {
                                  if ! __termode_has_flag -f "${'$'}@" && ! __termode_has_flag --rcfile "${'$'}@" && [ ! -f "${'$'}HOME/.nanorc" ] && [ -f "${'$'}TERMODE_USR/etc/nanorc" ]; then
                                    command nano --rcfile="${'$'}TERMODE_USR/etc/nanorc" "${'$'}@"
                                  else
                                    command nano "${'$'}@"
                                  fi
                                }
                                vim() {
                                  if ! __termode_has_flag -u "${'$'}@" && [ ! -f "${'$'}HOME/.vimrc" ] && [ -f "${'$'}TERMODE_USR/share/vim/vimrc" ]; then
                                    command vim -u "${'$'}TERMODE_USR/share/vim/vimrc" "${'$'}@"
                                  else
                                    command vim "${'$'}@"
                                  fi
                                }
                                vi() {
                                  vim "${'$'}@"
                                }
                                tmux() {
                                  if ! __termode_has_flag -f "${'$'}@" && [ ! -f "${'$'}HOME/.tmux.conf" ] && [ -f "${'$'}TERMODE_USR/etc/tmux.conf" ]; then
                                    command tmux -f "${'$'}TERMODE_USR/etc/tmux.conf" "${'$'}@"
                                  else
                                    command tmux "${'$'}@"
                                  fi
                                }
                                export -f __termode_prompt_dir __termode_osc7 __termode_has_flag ssh scp sftp ssh-add nano vim vi tmux >/dev/null 2>&1 || true
                                if [ -f "${'$'}HOME/.bashrc" ]; then
                                  . "${'$'}HOME/.bashrc"
                                fi
                                """.trimIndent() + "\n"
                            )
                        }
                        val sshConfigDir = java.io.File(etcDir, "ssh")
                        if (!sshConfigDir.exists()) sshConfigDir.mkdirs()
                        val termodeSshConfig = java.io.File(sshConfigDir, "termode_ssh_config")
                        if (!termodeSshConfig.exists()) {
                            val homePath = homeDir.absolutePath
                            termodeSshConfig.writeText(
                                """
                                # Termode OpenSSH client configuration (overrides Termux compiled-in HOME)
                                Include $homePath/.ssh/config
                                Host *
                                  UserKnownHostsFile $homePath/.ssh/known_hosts $homePath/.ssh/known_hosts2
                                  IdentityFile $homePath/.ssh/id_ed25519
                                  IdentityFile $homePath/.ssh/id_ecdsa
                                  IdentityFile $homePath/.ssh/id_rsa
                                  ServerAliveInterval 60
                                  ServerAliveCountMax 3
                                  AddKeysToAgent yes
                                """.trimIndent() + "\n"
                            )
                        }
                        val sshExec = java.io.File(applicationInfo.nativeLibraryDir, "libtermode_ssh_exec.so")
                        val gitSshCommand = if (sshExec.isFile && sshExec.canExecute()) {
                            "${sshExec.absolutePath} -F ${termodeSshConfig.absolutePath} -o StrictHostKeyChecking=accept-new"
                        } else {
                            "ssh -F ${termodeSshConfig.absolutePath} -o StrictHostKeyChecking=accept-new"
                        }
                        val bashLink = java.io.File(binDir, "bash")
                        val effectiveShell = if (useBash) {
                            if (bashLink.exists()) bashLink.absolutePath else bashExec.absolutePath
                        } else {
                            "/system/bin/sh"
                        }
                        val launchShellPath = if (useBash) bashExec.absolutePath else "/system/bin/sh"
                        val launchRcPath = if (useBash) bashRcFile.absolutePath else ""

                        val ptyInfo = nativeStartPty(
                            homeDir.absolutePath,
                            workingDir.absolutePath,
                            usrDir.absolutePath,
                            binDir.absolutePath,
                            tmpDir.absolutePath,
                            pathEnv,
                            launchShellPath,
                            launchRcPath,
                            arrayOf(
                                "PS1",
                                "ENV",
                                "SHELL",
                                "TERMODE_SHELL",
                                "COLORTERM",
                                "LANG",
                                "LC_ALL",
                                "TERMINFO",
                                "INPUTRC",
                                "CURL_CA_BUNDLE",
                                "SSL_CERT_FILE",
                                "HISTFILE",
                                "HISTSIZE",
                                "HISTCONTROL",
                                "TERMODE_PROJECTS",
                                "TERMODE_PREFIX",
                                "TERMODE_WORKSPACES",
                                "TERMODE_TMPDIR",
                                "TERMODE_CACHE",
                                "TERMODE_CONFIG",
                                "TERMODE_PREFERRED_CWD",
                                "GIT_CONFIG_NOSYSTEM",
                                "GIT_DISCOVERY_ACROSS_FILESYSTEM",
                                "GIT_TEMPLATE_DIR",
                                "GIT_SSH_COMMAND",
                                "XDG_CONFIG_HOME",
                                "LD_LIBRARY_PATH",
                                "OPENSSL_CONF",
                                "SSL_CERT_DIR",
                                "NODE_PATH",
                                "npm_config_prefix",
                                "npm_config_cache",
                                "PYTHONUSERBASE",
                                "PYTHONPATH",
                                "PYTHONHOME",
                                "VIM",
                                "VIMRUNTIME",
                                "TMUX_TMPDIR"
                            ),
                            arrayOf(
                                "termode:\$ ",
                                java.io.File(usrDir, "termode-shell-helpers.sh").absolutePath,
                                effectiveShell,
                                if (useBash) "bash" else "sh",
                                "truecolor",
                                "C.UTF-8",
                                "C.UTF-8",
                                java.io.File(usrDir, "share/terminfo").absolutePath,
                                java.io.File(etcDir, "inputrc").absolutePath,
                                java.io.File(etcDir, "tls/cert.pem").absolutePath,
                                java.io.File(etcDir, "tls/cert.pem").absolutePath,
                                java.io.File(homeDir, ".bash_history").absolutePath,
                                "2000",
                                "ignoredups:erasedups",
                                java.io.File(homeDir, "projects").absolutePath,
                                usrDir.absolutePath,
                                projectsDir.absolutePath,
                                usrTmpDir.absolutePath,
                                cacheDir.absolutePath,
                                configDir.absolutePath,
                                workingDir.absolutePath,
                                "1",
                                "1",
                                java.io.File(usrDir, "share/git-core/templates").absolutePath,
                                gitSshCommand,
                                configDir.absolutePath,
                                buildRuntimeLdLibraryPath(usrDir),
                                "/dev/null",
                                "/system/etc/security/cacerts",
                                "${java.io.File(usrDir, "lib/node_modules").absolutePath}:${npmGlobalLibDir.absolutePath}",
                                java.io.File(homeDir, ".npm-global").absolutePath,
                                java.io.File(homeDir, ".npm").absolutePath,
                                pythonUserDir.absolutePath,
                                "${java.io.File(usrDir, "lib/python3.14").absolutePath}:${java.io.File(usrDir, "lib/python3.14/site-packages").absolutePath}:${pythonUserLibDir.absolutePath}",
                                usrDir.absolutePath,
                                java.io.File(usrDir, "share/vim").absolutePath,
                                java.io.File(usrDir, "share/vim/vim92").absolutePath,
                                usrTmpDir.absolutePath
                            ),
                            cols,
                            rows
                        )

                        val masterFd = ptyInfo[0]
                        val pid = ptyInfo[1]

                        if (masterFd < 0 || pid < 0) {
                            val errorMsg = when (masterFd) {
                                -1 -> "PTY allocation failure: open(\"/dev/ptmx\") failed"
                                -2 -> "PTY allocation failure: grantpt() failed"
                                -3 -> "PTY allocation failure: unlockpt() failed"
                                -4 -> "PTY allocation failure: ptsname() failed"
                                -5 -> "PTY allocation failure: fork() failed"
                                else -> "Failed to allocate pseudo-terminal. Code: $masterFd"
                            }
                            result.error("PTY_ALLOCATION_FAILED", errorMsg, null)
                            return@setMethodCallHandler
                        }

                        realPtyMasterFds[sessionId] = masterFd
                        realPtyPids[sessionId] = pid
                        val exitFlag = AtomicBoolean(false)
                        realPtyExitFlags[sessionId] = exitFlag

                        // Read thread (16 KB UTF-8 boundary-safe decoder loop)
                        thread {
                            try {
                                val buffer = ByteArray(16384)
                                val utf8Decoder = Charsets.UTF_8.newDecoder()
                                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPLACE)
                                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPLACE)
                                val byteBuf = java.nio.ByteBuffer.allocate(32768)
                                val charBuf = java.nio.CharBuffer.allocate(16384)

                                while (true) {
                                    val currentFd = realPtyMasterFds[sessionId] ?: break
                                    val bytesRead = nativeRead(currentFd, buffer)
                                    if (bytesRead <= 0) {
                                        break
                                    }
                                    if (byteBuf.remaining() < bytesRead) {
                                        byteBuf.clear()
                                    }
                                    byteBuf.put(buffer, 0, bytesRead)
                                    byteBuf.flip()
                                    charBuf.clear()
                                    utf8Decoder.decode(byteBuf, charBuf, false)
                                    byteBuf.compact()
                                    charBuf.flip()
                                    if (charBuf.hasRemaining()) {
                                        val text = charBuf.toString()
                                        Handler(Looper.getMainLooper()).post {
                                            channel?.invokeMethod("realPtyOutput", mapOf("sessionId" to sessionId, "output" to text))
                                        }
                                    }
                                    if (bytesRead < 4096) {
                                        try {
                                            Thread.sleep(2)
                                        } catch (ex: InterruptedException) {
                                            break
                                        }
                                    }
                                }
                            } catch (e: Exception) {
                                // ignore
                            } finally {
                                cleanupRealPtySession(sessionId, notifyExit = true)
                            }
                        }

                        // Exit waiter thread (Zombie process reaper)
                        thread {
                            try {
                                nativeWaitPid(pid)
                            } catch (e: Exception) {
                                // ignore
                            } finally {
                                cleanupRealPtySession(sessionId, notifyExit = true)
                            }
                        }

                        syncForegroundServiceNotification()
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("PTY_START_FAILED", e.message, null)
                    }
                }
                "realPtyStatus" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val masterFd = realPtyMasterFds[sessionId]
                    val pid = realPtyPids[sessionId]
                    if (masterFd != null && pid != null) {
                        val cwd = try {
                            android.system.Os.readlink("/proc/$pid/cwd")
                        } catch (e: Exception) {
                            try {
                                java.io.File("/proc/$pid/cwd").canonicalPath
                            } catch (e2: Exception) {
                                null
                            }
                        }
                        result.success(mapOf("running" to true, "pid" to pid, "cwd" to cwd, "activeCount" to realPtyMasterFds.size))
                    } else {
                        result.success(mapOf("running" to false, "pid" to -1, "cwd" to null, "activeCount" to realPtyMasterFds.size))
                    }
                }
                "realPtyActiveSessions" -> {
                    val sessions = realPtyPids.map { (id, pid) ->
                        mapOf("sessionId" to id, "pid" to pid)
                    }
                    result.success(sessions)
                }
                "realPtyGetCwd" -> {
                    val sessionId = call.argument<String>("sessionId")
                    val pid = if (sessionId != null) realPtyPids[sessionId] else null
                    if (pid != null && pid > 0) {
                        val cwd = try {
                            android.system.Os.readlink("/proc/$pid/cwd")
                        } catch (e: Exception) {
                            try {
                                java.io.File("/proc/$pid/cwd").canonicalPath
                            } catch (e2: Exception) {
                                null
                            }
                        }
                        result.success(cwd)
                    } else {
                        result.success(null)
                    }
                }
                "realPtyResize" -> {
                    val sessionId = call.argument<String>("sessionId")
                    val cols = call.argument<Int>("cols")
                    val rows = call.argument<Int>("rows")
                    if (sessionId == null || cols == null || rows == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID, cols, or rows was null", null)
                        return@setMethodCallHandler
                    }
                    val masterFd = realPtyMasterFds[sessionId]
                    if (masterFd != null) {
                        val success = nativeResizePty(masterFd, cols, rows)
                        result.success(success)
                    } else {
                        result.error("NOT_RUNNING", "No active real PTY process found for session $sessionId", null)
                    }
                }
                "realPtyStop" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val stopped = cleanupRealPtySession(sessionId, notifyExit = false)
                    result.success(stopped)
                }
                "realPtySend" -> {
                    val sessionId = call.argument<String>("sessionId")
                    val text = call.argument<String>("text")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    if (text == null) {
                        result.error("INVALID_ARGUMENTS", "Text was null", null)
                        return@setMethodCallHandler
                    }
                    val masterFd = realPtyMasterFds[sessionId]
                    if (masterFd == null) {
                        result.error("NOT_RUNNING", "No active real PTY process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val data = (text + "\n").toByteArray(Charsets.UTF_8)
                            val written = nativeWrite(masterFd, data)
                            Handler(Looper.getMainLooper()).post {
                                result.success(written >= 0)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "realPtySendRaw" -> {
                    val sessionId = call.argument<String>("sessionId")
                    val text = call.argument<String>("text")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    if (text == null) {
                        result.error("INVALID_ARGUMENTS", "Text was null", null)
                        return@setMethodCallHandler
                    }
                    val masterFd = realPtyMasterFds[sessionId]
                    if (masterFd == null) {
                        result.error("NOT_RUNNING", "No active real PTY process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            val data = text.toByteArray(Charsets.UTF_8)
                            val written = nativeWrite(masterFd, data)
                            Handler(Looper.getMainLooper()).post {
                                result.success(written >= 0)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "realPtySendCtrlC" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val masterFd = realPtyMasterFds[sessionId]
                    if (masterFd == null) {
                        result.error("NOT_RUNNING", "No active real PTY process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            nativeWrite(masterFd, byteArrayOf(3))
                            Handler(Looper.getMainLooper()).post {
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "realPtySendCtrlD" -> {
                    val sessionId = call.argument<String>("sessionId")
                    if (sessionId == null) {
                        result.error("INVALID_ARGUMENTS", "Session ID was null", null)
                        return@setMethodCallHandler
                    }
                    val masterFd = realPtyMasterFds[sessionId]
                    if (masterFd == null) {
                        result.error("NOT_RUNNING", "No active real PTY process found for session $sessionId", null)
                        return@setMethodCallHandler
                    }
                    thread {
                        try {
                            nativeWrite(masterFd, byteArrayOf(4))
                            Handler(Looper.getMainLooper()).post {
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WRITE_FAILED", e.message, null)
                            }
                        }
                    }
                }
                "startBackgroundService" -> {
                    val holdWakeLock = call.argument<Boolean>("holdWakeLock")
                    val ptyCount = call.argument<Int>("ptyCount") ?: realPtyMasterFds.size
                    val serverCount = call.argument<Int>("serverCount") ?: activeBackgroundServerCount()
                    TermodeForegroundService.startOrUpdate(
                        this,
                        ptyCount = ptyCount,
                        serverCount = serverCount,
                        holdWakeLock = holdWakeLock
                    )
                    result.success(
                        buildBackgroundStatusMap(
                            ptyCountOverride = ptyCount,
                            serverCountOverride = serverCount,
                            runningOverride = true
                        )
                    )
                }
                "stopBackgroundService" -> {
                    TermodeForegroundService.stop(this)
                    result.success(buildBackgroundStatusMap(runningOverride = false, wakeLockOverride = false))
                }
                "updateBackgroundServiceStatus" -> {
                    val ptyCount = call.argument<Int>("ptyCount") ?: realPtyMasterFds.size
                    val serverCount = call.argument<Int>("serverCount") ?: activeBackgroundServerCount()
                    val autoStop = call.argument<Boolean>("autoStop") ?: false
                    if (autoStop && ptyCount == 0 && serverCount == 0 && !TermodeForegroundService.isWakeLockHeld) {
                        TermodeForegroundService.stop(this)
                        result.success(
                            buildBackgroundStatusMap(
                                ptyCountOverride = 0,
                                serverCountOverride = 0,
                                runningOverride = false
                            )
                        )
                    } else if (TermodeForegroundService.isServiceRunning || autoForegroundServiceEnabled) {
                        if (ptyCount > 0 || serverCount > 0 || TermodeForegroundService.isServiceRunning) {
                            TermodeForegroundService.startOrUpdate(
                                this,
                                ptyCount = ptyCount,
                                serverCount = serverCount
                            )
                            result.success(
                                buildBackgroundStatusMap(
                                    ptyCountOverride = ptyCount,
                                    serverCountOverride = serverCount,
                                    runningOverride = true
                                )
                            )
                        } else {
                            result.success(
                                buildBackgroundStatusMap(
                                    ptyCountOverride = 0,
                                    serverCountOverride = 0
                                )
                            )
                        }
                    } else {
                        result.success(buildBackgroundStatusMap())
                    }
                }
                "acquireWakeLock" -> {
                    val ptyCount = call.argument<Int>("ptyCount") ?: realPtyMasterFds.size
                    val serverCount = call.argument<Int>("serverCount") ?: activeBackgroundServerCount()
                    TermodeForegroundService.acquireWakeLock(this, ptyCount, serverCount)
                    result.success(
                        buildBackgroundStatusMap(
                            ptyCountOverride = ptyCount,
                            serverCountOverride = serverCount,
                            runningOverride = true,
                            wakeLockOverride = true
                        )
                    )
                }
                "releaseWakeLock" -> {
                    TermodeForegroundService.releaseWakeLock(this)
                    result.success(buildBackgroundStatusMap(wakeLockOverride = false))
                }
                "backgroundServiceStatus" -> {
                    result.success(buildBackgroundStatusMap())
                }
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    keepScreenOnEnabled = enabled
                    Handler(Looper.getMainLooper()).post {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(enabled)
                }
                "setAutoForegroundService" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autoForegroundServiceEnabled = enabled
                    if (!enabled && TermodeForegroundService.isServiceRunning && !TermodeForegroundService.isWakeLockHeld) {
                        TermodeForegroundService.stop(this)
                    } else if (enabled) {
                        syncForegroundServiceNotification()
                    }
                    result.success(buildBackgroundStatusMap())
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                        TermodeForegroundService.isNotificationPermissionGranted(this)
                    ) {
                        result.success(true)
                    } else {
                        pendingNotificationPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            NOTIFICATION_PERMISSION_REQUEST_CODE
                        )
                    }
                }
                "openBatteryOptimizationSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                            flags = Intent.FLAG_ACTIVITY_NEW_TASK
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        try {
                            val fallback = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                            }
                            startActivity(fallback)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "discoverToolchainPlugins" -> {
                    thread {
                        try {
                            val plugins = ToolchainPluginBridge.discoverPlugins(this)
                            Handler(Looper.getMainLooper()).post {
                                result.success(plugins)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PLUGIN_DISCOVERY_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "syncPluginSymlinks" -> {
                    val rawMounts = call.argument<Map<String, String>>("mounts") ?: emptyMap()
                    val rawLibDirs = call.argument<List<String>>("libDirs") ?: emptyList()
                    val rawSysroots = call.argument<List<Map<String, String>>>("sysroots") ?: emptyList()
                    thread {
                        try {
                            val summary = ToolchainPluginBridge.syncPluginSymlinks(
                                this,
                                mounts = rawMounts,
                                libDirs = rawLibDirs,
                                sysroots = rawSysroots
                            )
                            Handler(Looper.getMainLooper()).post {
                                result.success(summary)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("PLUGIN_SYNC_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "evaluateWxExecutionEnvironment" -> {
                    thread {
                        try {
                            val probe = ToolchainPluginBridge.evaluateWxExecutionEnvironment(this)
                            Handler(Looper.getMainLooper()).post {
                                result.success(probe)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("WX_PROBE_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "getStorageAudit" -> {
                    thread {
                        try {
                            val audit = buildStorageAuditMap()
                            Handler(Looper.getMainLooper()).post {
                                result.success(audit)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("STORAGE_AUDIT_ERROR", e.message, null)
                            }
                        }
                    }
                }
                "cleanStorageCaches" -> {
                    thread {
                        try {
                            val res = cleanSafeRuntimeCaches()
                            Handler(Looper.getMainLooper()).post {
                                result.success(res)
                            }
                        } catch (e: Exception) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("CACHE_CLEAN_ERROR", e.message, null)
                            }
                        }
                    }
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    private fun cleanupRealPtySession(sessionId: String, notifyExit: Boolean): Boolean {
        val flag = realPtyExitFlags.remove(sessionId)
        val masterFd = realPtyMasterFds.remove(sessionId)
        val pid = realPtyPids.remove(sessionId)
        if (masterFd == null && pid == null) {
            return false
        }
        val shouldNotify = flag == null || flag.compareAndSet(false, true)
        if (masterFd != null) {
            try {
                nativeClose(masterFd)
            } catch (_: Exception) {
            }
        }
        if (pid != null) {
            try {
                nativeKillProcessGroup(pid, 9)
            } catch (_: Exception) {
            }
        }
        if (notifyExit && shouldNotify) {
            Handler(Looper.getMainLooper()).post {
                channel?.invokeMethod("realPtyExit", mapOf("sessionId" to sessionId))
            }
        }
        syncForegroundServiceNotification()
        return true
    }

    private fun activeBackgroundServerCount(): Int {
        var count = 0
        for (entry in backgroundServers.values) {
            val alive = try {
                entry.process.isAlive
            } catch (_: Exception) {
                false
            }
            if (alive) count++
        }
        return count
    }

    private fun buildBackgroundStatusMap(
        ptyCountOverride: Int? = null,
        serverCountOverride: Int? = null,
        runningOverride: Boolean? = null,
        wakeLockOverride: Boolean? = null
    ): Map<String, Any?> {
        val ptyCount = ptyCountOverride ?: realPtyMasterFds.size
        val serverCount = serverCountOverride ?: activeBackgroundServerCount()
        val running = runningOverride ?: TermodeForegroundService.isServiceRunning
        val wakeHeld = wakeLockOverride ?: TermodeForegroundService.isWakeLockHeld
        return mapOf(
            "supported" to true,
            "serviceRunning" to running,
            "wakeLockHeld" to wakeHeld,
            "activePtyCount" to ptyCount,
            "activeServerCount" to serverCount,
            "notificationsGranted" to TermodeForegroundService.isNotificationPermissionGranted(this),
            "ignoringBatteryOptimizations" to TermodeForegroundService.isIgnoringBatteryOptimizations(this),
            "keepScreenOn" to keepScreenOnEnabled,
            "autoForegroundService" to autoForegroundServiceEnabled,
            "notificationSummary" to TermodeForegroundService.formatContentText(ptyCount, serverCount, wakeHeld)
        )
    }

    private fun syncForegroundServiceNotification() {
        if (isDestroyingActivity || !autoForegroundServiceEnabled) return
        val ptyCount = realPtyMasterFds.size
        val serverCount = activeBackgroundServerCount()
        if (ptyCount > 0 || serverCount > 0) {
            TermodeForegroundService.startOrUpdate(
                this,
                ptyCount = ptyCount,
                serverCount = serverCount
            )
        } else if (TermodeForegroundService.isServiceRunning && !TermodeForegroundService.isWakeLockHeld) {
            TermodeForegroundService.stop(this)
        }
    }

    private fun computeDirectorySizeBytes(dir: java.io.File): Long {
        if (!dir.exists()) return 0L
        var total = 0L
        val stack = ArrayDeque<java.io.File>()
        stack.addLast(dir)
        while (stack.isNotEmpty()) {
            val current = stack.removeLast()
            val path = try {
                android.system.Os.lstat(current.absolutePath)
                if (android.system.OsConstants.S_ISLNK(android.system.Os.lstat(current.absolutePath).st_mode)) {
                    continue
                }
                current
            } catch (_: Exception) {
                current
            }
            if (path.isFile) {
                total += path.length()
            } else if (path.isDirectory) {
                path.listFiles()?.forEach { child -> stack.addLast(child) }
            }
        }
        return total
    }

    private fun buildStorageAuditMap(): Map<String, Any?> {
        val root = filesDir.canonicalFile
        val statFs = StatFs(root.absolutePath)
        val totalFsBytes = statFs.totalBytes
        val availFsBytes = statFs.availableBytes
        val homeDir = java.io.File(root, "home")
        val usrDir = java.io.File(root, "usr")
        val tmpDir = java.io.File(root, "tmp")
        val usrTmpDir = java.io.File(usrDir, "tmp")
        val npmCacheDir = java.io.File(homeDir, ".npm")
        val pipCacheDir = java.io.File(homeDir, ".cache/pip")
        val workspacesDir = java.io.File(homeDir, "workspaces")
        val projectsDir = java.io.File(homeDir, "projects")

        val homeBytes = computeDirectorySizeBytes(homeDir)
        val usrBytes = computeDirectorySizeBytes(usrDir)
        val tmpBytes = computeDirectorySizeBytes(tmpDir) + computeDirectorySizeBytes(usrTmpDir)
        val cacheBytes = computeDirectorySizeBytes(npmCacheDir) + computeDirectorySizeBytes(pipCacheDir)
        val workspaceBytes = computeDirectorySizeBytes(workspacesDir) + computeDirectorySizeBytes(projectsDir)

        return mapOf(
            "supported" to true,
            "rootPath" to root.absolutePath,
            "filesystemTotalBytes" to totalFsBytes,
            "filesystemAvailableBytes" to availFsBytes,
            "appStorageUsedBytes" to (homeBytes + usrBytes + computeDirectorySizeBytes(tmpDir)),
            "homeBytes" to homeBytes,
            "usrBytes" to usrBytes,
            "tmpBytes" to tmpBytes,
            "packageCacheBytes" to cacheBytes,
            "workspaceBytes" to workspaceBytes,
            "allowBackupDisabled" to ((applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_ALLOW_BACKUP) == 0),
            "loopbackOnlyCleartext" to true,
            "ptyReadBufferBytes" to 16384
        )
    }

    private fun cleanSafeRuntimeCaches(): Map<String, Any?> {
        val root = filesDir.canonicalFile
        val beforeAudit = buildStorageAuditMap()
        val beforeTmp = (beforeAudit["tmpBytes"] as? Long) ?: 0L
        val beforeCache = (beforeAudit["packageCacheBytes"] as? Long) ?: 0L
        var deletedEntries = 0
        var freedBytes = 0L

        val now = System.currentTimeMillis()
        val staleThresholdMs = 60_000L
        val tmpDirs = listOf(java.io.File(root, "tmp"), java.io.File(root, "usr/tmp"))
        for (dir in tmpDirs) {
            if (!dir.isDirectory) continue
            dir.listFiles()?.forEach { child ->
                // Preserve active tmux sockets and very recent files
                if (child.name.startsWith("tmux-")) return@forEach
                if (now - child.lastModified() < staleThresholdMs) return@forEach
                val size = computeDirectorySizeBytes(child)
                if (child.deleteRecursively()) {
                    deletedEntries++
                    freedBytes += size
                }
            }
        }

        val cacheDirs = listOf(
            java.io.File(root, "home/.npm/_cacache"),
            java.io.File(root, "home/.cache/pip")
        )
        for (cDir in cacheDirs) {
            if (!cDir.isDirectory) continue
            cDir.listFiles()?.forEach { child ->
                val size = computeDirectorySizeBytes(child)
                if (child.deleteRecursively()) {
                    deletedEntries++
                    freedBytes += size
                }
            }
        }

        val afterAudit = buildStorageAuditMap()
        return mapOf(
            "deletedEntries" to deletedEntries,
            "freedBytes" to freedBytes,
            "beforeReclaimableBytes" to (beforeTmp + beforeCache),
            "afterAudit" to afterAudit
        )
    }

    private fun buildRuntimeLdLibraryPath(usrDir: java.io.File): String {
        val base = "${java.io.File(usrDir, "lib").absolutePath}:${applicationInfo.nativeLibraryDir}"
        val pluginDirs = ToolchainPluginBridge.readPluginLdPath(usrDir)
        return if (pluginDirs.isNotEmpty()) "$base:$pluginDirs" else base
    }

    private fun stopAllRuntimeProcessesForExit() {
        val sessionIds = realPtyMasterFds.keys.toList()
        for (sid in sessionIds) {
            cleanupRealPtySession(sid, notifyExit = true)
        }
        for (entry in backgroundServers.values) {
            try {
                entry.process.destroy()
                entry.process.destroyForcibly()
            } catch (_: Exception) {
            }
            activeProcesses.remove(entry.id)
        }
        backgroundServers.clear()
    }

    private fun supportsDelete(childUri: Uri): Boolean {
        try {
            val projection = arrayOf(DocumentsContract.Document.COLUMN_FLAGS)
            contentResolver.query(childUri, projection, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val flags = cursor.getInt(0)
                    return (flags and DocumentsContract.Document.FLAG_SUPPORTS_DELETE) != 0
                }
            }
        } catch (e: Exception) {
            // ignore
        }
        return false
    }

    private fun findChildUri(directoryUri: Uri, filename: String): Uri? {
        val docId = DocumentsContract.getTreeDocumentId(directoryUri)
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(directoryUri, docId)
        
        contentResolver.query(
            childrenUri,
            arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null, null, null
        )?.use { cursor ->
            val idIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            while (cursor.moveToNext()) {
                if (idIndex != -1 && nameIndex != -1) {
                    val name = cursor.getString(nameIndex)
                    if (name == filename) {
                        val childId = cursor.getString(idIndex)
                        return DocumentsContract.buildDocumentUriUsingTree(directoryUri, childId)
                    }
                }
            }
        }
        return null
    }

    private fun getProcessId(process: Process): Int {
        try {
            val pidMethod = process.javaClass.getMethod("pid")
            return (pidMethod.invoke(process) as Long).toInt()
        } catch (e: Exception) {
            try {
                val field = process.javaClass.getDeclaredField("pid")
                field.isAccessible = true
                return field.getInt(process)
            } catch (ex: Exception) {
                return -1
            }
        }
    }

    private external fun nativeStartPty(
        homeDir: String,
        workingDir: String,
        usrDir: String,
        binDir: String,
        tmpDir: String,
        pathEnv: String,
        shellPath: String,
        rcFile: String,
        envKeys: Array<String>,
        envValues: Array<String>,
        cols: Int,
        rows: Int
    ): IntArray

    private external fun nativeResizePty(fd: Int, cols: Int, rows: Int): Boolean
    private external fun nativeKillProcessGroup(pid: Int, sig: Int): Boolean
    private external fun nativeWaitPid(pid: Int): Int

    private external fun nativeRead(fd: Int, buffer: ByteArray): Int
    private external fun nativeWrite(fd: Int, data: ByteArray): Int
    private external fun nativeClose(fd: Int)

    // Bundled runtime proof (v0.28)
    private external fun nativeProofToken(): String
    private external fun nativeEchoProof(input: String): String

    // Tiny native tool proof (v0.29)
    private external fun nativeToolEcho(input: String): String
    private external fun nativeToolCwd(): String
    private external fun nativeToolPid(): Int
    private external fun nativeToolAbi(): String
    private external fun nativeToolHash(input: String): String
    private external fun nativeToolTime(): Long

    // Tiny JS proof (v0.31)
    private external fun jsProofEvalNative(input: String): String
    private external fun jsProofDoctorNative(): Boolean

    // Builds a safe, limited environment summary. Only a fixed whitelist of
    // keys is exposed; nothing else from the process environment is returned.
    private fun nativeToolEnvSummary(): Map<String, String> {
        val homeDir = java.io.File(filesDir, "home").absolutePath
        val usrDir = java.io.File(filesDir, "usr").absolutePath
        val binDir = java.io.File(filesDir, "usr/bin").absolutePath
        val tmpDir = java.io.File(filesDir, "tmp").absolutePath
        val usrTmpDir = java.io.File(filesDir, "usr/tmp").absolutePath
        val projectsDir = java.io.File(filesDir, "home/projects").absolutePath
        val cacheDir = java.io.File(filesDir, "home/cache").absolutePath
        val configDir = java.io.File(filesDir, "home/config").absolutePath
        return mapOf(
            "HOME" to (System.getenv("HOME") ?: homeDir),
            "TMPDIR" to (System.getenv("TMPDIR") ?: tmpDir),
            "TERMODE_HOME" to homeDir,
            "TERMODE_USR" to usrDir,
            "TERMODE_PREFIX" to usrDir,
            "TERMODE_BIN" to binDir,
            "TERMODE_WORKSPACES" to projectsDir,
            "TERMODE_TMPDIR" to usrTmpDir,
            "TERMODE_CACHE" to cacheDir,
            "TERMODE_CONFIG" to configDir
        )
    }

    companion object {
        init {
            System.loadLibrary("termode_pty")
        }
    }
}
