package com.smelnikowww.music

import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.documentfile.provider.DocumentFile
import java.io.File

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private val nativeExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val progressChannel = MethodChannel(messenger, "music/gitProgress")
        val gitBridge = GitBridge(progressChannel)
        MethodChannel(messenger, "music/git").setMethodCallHandler { call, result ->
            gitBridge.handle(call, result)
        }
        val fsProgressChannel = MethodChannel(messenger, "music/fsProgress")
        MethodChannel(messenger, "music/fs").setMethodCallHandler { call, result ->
            if (call.method != "backupDirectoryToTree") {
                result.error("fsError", "Unknown fs method: ${call.method}", null)
                return@setMethodCallHandler
            }
            val argsMap = (call.arguments as? Map<*, *>)?.entries
                ?.associate { it.key.toString() to it.value } ?: emptyMap()
            val uri = argsMap["uri"] as? String
            val sourcePath = argsMap["sourcePath"] as? String
            val folderName = argsMap["folderName"] as? String ?: "Музыка"
            if (uri == null || sourcePath == null) {
                result.error("fsError", "Missing uri or sourcePath", null)
                return@setMethodCallHandler
            }
            nativeExecutor.execute {
                try {
                    val folder = copyBackupToTree(uri, File(sourcePath), folderName, fsProgressChannel)
                    runOnUiThread { result.success(mapOf("folder" to folder)) }
                } catch (t: Throwable) {
                    runOnUiThread {
                        result.error("fsError", t.message ?: "Backup copy failed", null)
                    }
                }
            }
        }
        MethodChannel(messenger, "music/7z").setMethodCallHandler { call, result ->
            if (call.method != "execute") {
                result.error("commandFailed", "Unknown 7z method: ${call.method}", null)
                return@setMethodCallHandler
            }
            val argsMap = (call.arguments as? Map<*, *>)?.entries
                ?.associate { it.key.toString() to it.value } ?: emptyMap()
            val rawArgs = (argsMap["args"] as? List<*>)?.map { it.toString() }?.toTypedArray()
                ?: emptyArray()
            val password = argsMap["password"] as? String
            val workDir = argsMap["workingDirectory"] as? String
            nativeExecutor.execute {
                try {
                    val output = SevenZipNative.execute(rawArgs, password, workDir)
                    runOnUiThread { result.success(output.toList()) }
                } catch (t: Throwable) {
                    runOnUiThread {
                        result.error("commandFailed", t.message ?: "Native 7z error", null)
                    }
                }
            }
        }
    }

    private fun emitFsProgress(channel: MethodChannel, totalBytes: Long, completedBytes: Long, detail: String) {
        mainHandler.post {
            channel.invokeMethod(
                "progress",
                mapOf(
                    "totalBytes" to totalBytes,
                    "completedBytes" to completedBytes,
                    "detail" to detail
                )
            )
        }
    }

    private fun copyBackupToTree(
        uriString: String,
        sourceDir: File,
        folderName: String,
        progressChannel: MethodChannel
    ): String {
        if (!sourceDir.exists()) {
            throw IllegalStateException("Источник бэкапа не найден")
        }
        val tree = DocumentFile.fromTreeUri(applicationContext, Uri.parse(uriString))
            ?: throw IllegalStateException("Не удалось открыть выбранную папку")
        val baseName = folderName.ifEmpty { "Музыка" }
        var targetName = baseName
        var counter = 2
        while (tree.findFile(targetName) != null) {
            targetName = "$baseName ($counter)"
            counter++
        }
        val targetRoot = tree.createDirectory(targetName)
            ?: throw IllegalStateException("Не удалось создать папку $targetName")
        val files = sourceDir.walkTopDown().filter { it.isFile }.toList()
        val totalBytes = files.sumOf { it.length() }
        var completedBytes = 0L
        emitFsProgress(progressChannel, totalBytes, 0L, "0 / ${files.size}")
        var fileIndex = 0
        for (file in files) {
            fileIndex++
            val relative = file.relativeTo(sourceDir).path
                .split(File.separatorChar)
                .filter { it.isNotEmpty() }
            var parent = targetRoot
            for (i in 0 until relative.size - 1) {
                val part = relative[i]
                parent = parent.findFile(part)
                    ?: parent.createDirectory(part)
                    ?: throw IllegalStateException("Не удалось создать папку $part")
            }
            val name = relative.last()
            val newFile = parent.createFile(mimeTypeFor(name), name)
                ?: throw IllegalStateException("Не удалось создать файл $name")
            var lastEmit = 0L
            file.inputStream().use { input ->
                val output = contentResolver.openOutputStream(newFile.uri)
                    ?: throw IllegalStateException("Не удалось открыть $name для записи")
                output.use { out ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                        completedBytes += read
                        if (completedBytes - lastEmit >= 512 * 1024) {
                            lastEmit = completedBytes
                            emitFsProgress(
                                progressChannel,
                                totalBytes,
                                completedBytes,
                                "$fileIndex / ${files.size} · $name"
                            )
                        }
                    }
                }
            }
            emitFsProgress(
                progressChannel,
                totalBytes,
                completedBytes,
                "$fileIndex / ${files.size} · $name"
            )
        }
        return targetName
    }

    private fun mimeTypeFor(name: String): String {
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return "application/octet-stream"
        val ext = name.substring(dot + 1).lowercase()
        return android.webkit.MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(ext) ?: "application/octet-stream"
    }
}
