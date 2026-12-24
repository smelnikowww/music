package com.smelnikowww.music

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.eclipse.jgit.api.Git
import org.eclipse.jgit.api.ResetCommand
import org.eclipse.jgit.api.errors.GitAPIException
import org.eclipse.jgit.api.errors.TransportException
import org.eclipse.jgit.lib.CommitBuilder
import org.eclipse.jgit.lib.PersonIdent
import org.eclipse.jgit.lib.ProgressMonitor
import org.eclipse.jgit.lib.Ref
import org.eclipse.jgit.lib.Repository
import org.eclipse.jgit.revwalk.RevWalk
import org.eclipse.jgit.transport.PushResult
import org.eclipse.jgit.transport.RefLeaseSpec
import org.eclipse.jgit.transport.RefSpec
import org.eclipse.jgit.transport.RemoteRefUpdate
import org.eclipse.jgit.transport.UsernamePasswordCredentialsProvider
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

class GitBridgeException(val code: String, message: String) : Exception(message)

class GitBridge(private val progressChannel: MethodChannel? = null) {
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val args = (call.arguments as? Map<*, *>)?.entries
            ?.associate { it.key.toString() to it.value } ?: emptyMap()
        executor.execute {
            try {
                val value = execute(call.method, args)
                mainHandler.post { result.success(value) }
            } catch (e: GitBridgeException) {
                mainHandler.post { result.error(e.code, redact(e.message ?: "Git error", args), null) }
            } catch (e: Throwable) {
                val mapped = mapException(e, args)
                mainHandler.post { result.error(mapped.code, redact(mapped.message ?: "Git error", args), null) }
            }
        }
    }

    fun execute(method: String, args: Map<String, Any?>): Any? {
        return when (method) {
            "validateBranch" -> validateBranch(args.str("branch"))
            "initRepository" -> initRepository(args)
            "fetch" -> fetch(args)
            "remoteHead" -> remoteHead(args)
            "remoteCommits" -> remoteCommits(args)
            "inspectRemote" -> inspectRemote(args)
            "commitFile" -> commitFile(args)
            "commitAll" -> commitAll(args)
            "push" -> push(args)
            "forcePushWithLease" -> forcePushWithLease(args)
            "resetToRemote" -> resetToRemote(args)
            "trimHistory" -> trimHistory(args)
            else -> throw GitBridgeException("commandFailed", "Unknown Git method: $method")
        }
    }

    private fun Map<String, Any?>.str(key: String): String = this[key] as? String ?: ""
    private fun Map<String, Any?>.bool(key: String): Boolean = this[key] as? Boolean ?: false

    private fun credentials(args: Map<String, Any?>): UsernamePasswordCredentialsProvider? {
        val token = args.str("token")
        if (token.isEmpty()) return null
        val username = args.str("username").ifEmpty { "x-access-token" }
        return UsernamePasswordCredentialsProvider(username, token)
    }

    private fun repoDir(args: Map<String, Any?>): File = File(args.str("repoDir"))
    private fun branch(args: Map<String, Any?>): String = args.str("branch")

    private fun openRepo(args: Map<String, Any?>): Repository {
        val dir = repoDir(args)
        if (!File(dir, ".git").exists()) {
            throw GitBridgeException("notARepository", "Локальный Git-репозиторий не найден.")
        }
        return Git.open(dir).repository
    }

    private fun validateBranch(branch: String): Boolean {
        if (branch.isEmpty() || branch != branch.trim()) return false
        if (branch.startsWith("-") || branch.contains("..") || branch.contains(" ")) return false
        return Repository.isValidRefName("refs/heads/$branch")
    }

    private fun lsRemoteHeads(remoteUrl: String, cp: UsernamePasswordCredentialsProvider?): Map<String, String> {
        val cmd = Git.lsRemoteRepository()
            .setRemote(remoteUrl)
            .setHeads(true)
            .setTimeout(60)
        if (cp != null) cmd.setCredentialsProvider(cp)
        val refs = cmd.call()
        return refs.associate { it.name to it.objectId.name }
    }

    private fun configureRepo(git: Git, remoteUrl: String) {
        val config = git.repository.config
        config.setString("remote", "origin", "url", remoteUrl)
        config.setString("remote", "origin", "fetch", "+refs/heads/*:refs/remotes/origin/*")
        config.setString("user", null, "name", "Music")
        config.setString("user", null, "email", "music@local")
        config.setString("core", null, "autocrlf", "false")
        config.setString("commit", null, "gpgsign", "false")
        config.save()
    }

    private fun initRepository(args: Map<String, Any?>): Any? {
        val dir = repoDir(args)
        val branch = branch(args)
        if (!validateBranch(branch)) {
            throw GitBridgeException("invalidBranch", "Некорректное имя ветки: $branch")
        }
        val remoteUrl = args.str("remoteUrl")
        val cp = credentials(args)
        dir.mkdirs()
        val gitDir = File(dir, ".git")

        if (!gitDir.exists()) {
            val heads = lsRemoteHeads(remoteUrl, cp)
            val hasBranch = heads.containsKey("refs/heads/$branch")
            if (hasBranch) {
                val clone = Git.cloneRepository()
                    .setURI(remoteUrl)
                    .setDirectory(dir)
                    .setBranch(branch)
                    .setCloneAllBranches(false)
                    .setProgressMonitor(progressMonitor())
                if (cp != null) clone.setCredentialsProvider(cp)
                val git = clone.call()
                try {
                    configureRepo(git, remoteUrl)
                } finally {
                    git.close()
                }
            } else if (heads.isNotEmpty()) {
                throw GitBridgeException("branchMissing", "В репозитории нет ветки $branch.")
            } else {
                val git = Git.init().setDirectory(dir).setInitialBranch(branch).call()
                try {
                    git.repository.config.setString("remote", "origin", "url", remoteUrl)
                    configureRepo(git, remoteUrl)
                } finally {
                    git.close()
                }
            }
        } else {
            Git.open(dir).use { git ->
                configureRepo(git, remoteUrl)
                val heads = lsRemoteHeads(remoteUrl, cp)
                if (heads.containsKey("refs/heads/$branch")) {
                    fetchWithGit(git, cp, progressMonitor())
                    val remoteId = git.repository.resolve("refs/remotes/origin/$branch")
                    if (remoteId != null) {
                        checkoutOrReset(git, branch, remoteId.name)
                    }
                } else if (heads.isNotEmpty()) {
                    throw GitBridgeException("branchMissing", "В репозитории нет ветки $branch.")
                }
            }
        }
        return null
    }

    private fun checkoutOrReset(git: Git, branch: String, remoteSha: String) {
        val repo = git.repository
        val hasLocalBranch = repo.findRef("refs/heads/$branch") != null
        if (hasLocalBranch) {
            git.checkout().setName(branch).setForced(true).call()
            git.reset().setMode(ResetCommand.ResetType.HARD).setRef(remoteSha).call()
        } else {
            val update = repo.updateRef("refs/heads/$branch")
            update.setNewObjectId(repo.resolve(remoteSha))
            update.forceUpdate()
            // HEAD may still be unborn on this branch; reset brings index/worktree in sync.
            git.checkout().setName(branch).setForced(true).call()
            git.reset().setMode(ResetCommand.ResetType.HARD).setRef(remoteSha).call()
        }
    }

    private fun fetchWithGit(git: Git, cp: UsernamePasswordCredentialsProvider?, monitor: ProgressMonitor? = null) {
        val cmd = git.fetch()
            .setRemote("origin")
            .setRemoveDeletedRefs(true)
            .setTimeout(300)
        if (cp != null) cmd.setCredentialsProvider(cp)
        if (monitor != null) cmd.setProgressMonitor(monitor)
        cmd.call()
    }

    private fun fetch(args: Map<String, Any?>): Any? {
        Git.open(repoDir(args)).use { git ->
            fetchWithGit(git, credentials(args), progressMonitor())
        }
        return null
    }

    private fun remoteHead(args: Map<String, Any?>): String? {
        val repo = openRepo(args)
        repo.use {
            return it.resolve("refs/remotes/origin/${branch(args)}")?.name
        }
    }

    private fun remoteCommits(args: Map<String, Any?>): List<Map<String, Any?>> {
        Git.open(repoDir(args)).use { git ->
            fetchWithGit(git, credentials(args), progressMonitor())
            val repo = git.repository
            val branch = branch(args)
            val ref = repo.resolve("refs/remotes/origin/$branch")
                ?: throw GitBridgeException("branchMissing", "В удалённом репозитории нет ветки $branch.")
            val rawLimit = args["limit"]
            val limit = ((rawLimit as? Number)?.toInt() ?: 50).coerceIn(1, 200)
            val commits = ArrayList<Map<String, Any?>>()
            RevWalk(repo).use { rw ->
                rw.markStart(rw.parseCommit(ref))
                for (commit in rw) {
                    if (commits.size >= limit) break
                    commits.add(
                        mapOf(
                            "sha" to commit.name,
                            "shortSha" to commit.abbreviate(7).name(),
                            "author" to commit.authorIdent.name,
                            "dateMillis" to commit.authorIdent.`when`.time,
                            "subject" to commit.shortMessage
                        )
                    )
                }
            }
            return commits
        }
    }

    private fun isWorkingTreeDirty(repo: Repository): Boolean {
        val status = Git(repo).status().call()
        return !status.isClean ||
            status.untracked.isNotEmpty() ||
            status.added.isNotEmpty() ||
            status.changed.isNotEmpty() ||
            status.modified.isNotEmpty() ||
            status.removed.isNotEmpty() ||
            status.missing.isNotEmpty()
    }

    private fun inspectRemote(args: Map<String, Any?>): Map<String, Any?> {
        Git.open(repoDir(args)).use { git ->
            val repo = git.repository
            val branch = branch(args)
            val local = repo.resolve("HEAD")?.name
            val remoteTracked = repo.resolve("refs/remotes/origin/$branch")?.name
            val dirty = isWorkingTreeDirty(repo)
            val remoteUrl = repo.config.getString("remote", "origin", "url")
                ?: throw GitBridgeException("commandFailed", "Не настроен адрес удалённого репозитория origin.")
            val heads = lsRemoteHeads(remoteUrl, credentials(args))
            val remote = heads["refs/heads/$branch"]
            val relation = when {
                local == remote -> "upToDate"
                remote == null -> "localAhead"
                local == null -> "remoteAhead"
                remoteTracked == remote -> {
                    RevWalk(repo).use { rw ->
                        val localCommit = rw.parseCommit(repo.resolve(local))
                        val remoteCommit = rw.parseCommit(repo.resolve(remote))
                        when {
                            rw.isMergedInto(localCommit, remoteCommit) -> "remoteAhead"
                            rw.isMergedInto(remoteCommit, localCommit) -> "localAhead"
                            else -> "diverged"
                        }
                    }
                }
                local == remoteTracked -> "remoteAhead"
                else -> "diverged"
            }
            return mapOf(
                "localHead" to local,
                "remoteHead" to remote,
                "relation" to relation,
                "workingTreeDirty" to dirty,
                "localStateChanges" to args.bool("localStateChanges"),
            )
        }
    }

    private fun commitFile(args: Map<String, Any?>): Boolean {
        val repoDir = repoDir(args)
        val source = File(args.str("sourcePath"))
        val relative = args.str("relativePath")
        if (relative.contains("..") || relative.startsWith("/") || relative.startsWith("\\")) {
            throw GitBridgeException("commandFailed", "Недопустимый путь файла в репозитории.")
        }
        val target = File(repoDir, relative)
        target.parentFile?.mkdirs()
        source.copyTo(target, overwrite = true)
        Git.open(repoDir).use { git ->
            git.add().addFilepattern(relative).call()
            val status = git.status().call()
            val hasStaged = status.added.isNotEmpty() || status.changed.isNotEmpty() ||
                status.modified.isNotEmpty() || status.removed.isNotEmpty()
            if (!hasStaged) return false
            git.commit().setMessage(args.str("message")).call()
            return true
        }
    }

    private fun commitAll(args: Map<String, Any?>): Boolean {
        Git.open(repoDir(args)).use { git ->
            git.add().addFilepattern(".").call()
            git.add().setUpdate(true).addFilepattern(".").call()
            val status = git.status().call()
            val hasStaged = status.added.isNotEmpty() || status.changed.isNotEmpty() ||
                status.modified.isNotEmpty() || status.removed.isNotEmpty()
            if (!hasStaged) return false
            git.commit().setMessage(args.str("message").ifEmpty { "Update music" }).call()
            return true
        }
    }

    private fun emitProgress(title: String, completed: Int, total: Int) {
        mainHandler.post {
            progressChannel?.invokeMethod(
                "progress",
                mapOf("title" to title, "completed" to completed, "total" to total)
            )
        }
    }

    private fun progressMonitor(): ProgressMonitor = object : ProgressMonitor {
        private var title: String = ""
        private var total: Int = 0
        override fun start(totalTasks: Int) {}
        override fun beginTask(title: String, totalWork: Int) {
            this.title = title
            this.total = totalWork
            emitProgress(title, 0, totalWork)
        }
        override fun update(completed: Int) {
            emitProgress(title, completed, total)
        }
        override fun endTask() {}
        override fun isCancelled(): Boolean = false
        override fun showDuration(showDuration: Boolean) {}
    }

    private fun pushStatusError(results: Iterable<PushResult>) {
        for (result in results) {
            for (update in result.remoteUpdates) {
                val status = update.status
                if (status != RemoteRefUpdate.Status.OK && status != RemoteRefUpdate.Status.UP_TO_DATE) {
                    val code = when (status) {
                        RemoteRefUpdate.Status.REJECTED_NONFASTFORWARD -> "nonFastForward"
                        else -> classifyMessage(update.message ?: status.name)
                    }
                    throw GitBridgeException(code, update.message ?: "Push rejected: $status")
                }
            }
        }
    }

    private fun push(args: Map<String, Any?>): Any? {
        Git.open(repoDir(args)).use { git ->
            val branch = branch(args)
            val cmd = git.push()
                .setRemote("origin")
                .setRefSpecs(RefSpec("HEAD:refs/heads/$branch"))
                .setTimeout(300)
                .setProgressMonitor(progressMonitor())
            credentials(args)?.let { cmd.setCredentialsProvider(it) }
            pushStatusError(cmd.call())
        }
        return null
    }

    private fun forcePushWithLease(args: Map<String, Any?>): Any? {
        Git.open(repoDir(args)).use { git ->
            val branch = branch(args)
            val expected = args.str("expectedRemoteSha")
            val cmd = git.push()
                .setRemote("origin")
                .setRefSpecs(RefSpec("HEAD:refs/heads/$branch"))
                .setForce(true)
                .setRefLeaseSpecs(RefLeaseSpec("refs/heads/$branch", expected))
                .setTimeout(300)
                .setProgressMonitor(progressMonitor())
            credentials(args)?.let { cmd.setCredentialsProvider(it) }
            pushStatusError(cmd.call())
        }
        return null
    }

    private fun resetToRemote(args: Map<String, Any?>): Any? {
        Git.open(repoDir(args)).use { git ->
            fetchWithGit(git, credentials(args), progressMonitor())
            val branch = branch(args)
            val remote = git.repository.resolve("refs/remotes/origin/$branch")
                ?: throw GitBridgeException("branchMissing", "В удалённом репозитории нет ветки $branch.")
            git.reset().setMode(ResetCommand.ResetType.HARD).setRef(remote.name).call()
            try {
                git.clean().setCleanDirectories(true).setIgnore(false).call()
            } catch (_: Throwable) {
                // Clean is best-effort; reset already restored tracked files.
            }
        }
        return null
    }

    private fun trimHistory(args: Map<String, Any?>): String {
        Git.open(repoDir(args)).use { git ->
            val repo = git.repository
            val branch = branch(args)
            if (isWorkingTreeDirty(repo)) {
                throw GitBridgeException("dirtyWorkingTree", "Нельзя очистить историю при незакоммиченных изменениях.")
            }
            val local = repo.resolve("HEAD")?.name
            val remote = repo.resolve("refs/remotes/origin/$branch")?.name
            if (local == null || remote == null || local != remote) {
                throw GitBridgeException("notSynced", "Очистка истории доступна только при синхронизированном состоянии.")
            }
            val newId: org.eclipse.jgit.lib.ObjectId
            RevWalk(repo).use { rw ->
                val head = rw.parseCommit(repo.resolve(local))
                val tree = head.tree
                val person = PersonIdent("Music", "music@local")
                val commit = CommitBuilder()
                commit.setTreeId(tree)
                commit.setAuthor(person)
                commit.setCommitter(person)
                commit.setMessage(args.str("message").ifEmpty { "Trim history" })
                val inserter = repo.newObjectInserter()
                try {
                    newId = inserter.insert(commit)
                    inserter.flush()
                } finally {
                    inserter.close()
                }
            }
            val cmd = git.push()
                .setRemote("origin")
                .setRefSpecs(RefSpec("${newId.name}:refs/heads/$branch"))
                .setForce(true)
                .setRefLeaseSpecs(RefLeaseSpec("refs/heads/$branch", remote))
                .setTimeout(300)
                .setProgressMonitor(progressMonitor())
            credentials(args)?.let { cmd.setCredentialsProvider(it) }
            pushStatusError(cmd.call())

            val updateLocal = repo.updateRef("refs/heads/$branch")
            updateLocal.setNewObjectId(newId)
            updateLocal.forceUpdate()
            val updateRemote = repo.updateRef("refs/remotes/origin/$branch")
            updateRemote.setNewObjectId(newId)
            updateRemote.forceUpdate()
            return newId.name
        }
    }

    private fun mapException(error: Throwable, args: Map<String, Any?>): GitBridgeException {
        val raw = (error.message ?: error.toString())
        return when {
            error is GitBridgeException -> GitBridgeException(error.code, raw)
            error is TransportException || error is GitAPIException || error is IOException ->
                GitBridgeException(classifyMessage(raw), "Операция Git завершилась с ошибкой.")
            else -> GitBridgeException("commandFailed", "Операция Git завершилась с ошибкой.")
        }
    }

    private fun classifyMessage(message: String): String {
        val lower = message.lowercase()
        return when {
            lower.contains("authentication") || lower.contains("not authorized") ||
                lower.contains("permission denied") || lower.contains("401") ||
                lower.contains("403") || lower.contains("repository not found") ||
                lower.contains("username") && lower.contains("password") -> "authFailed"
            lower.contains("unknownhost") || lower.contains("could not resolve") ||
                lower.contains("connection") || lower.contains("timed out") ||
                lower.contains("network") || lower.contains("unable to access") -> "network"
            lower.contains("non-fast-forward") || lower.contains("rejected") ||
                lower.contains("lease") || lower.contains("stale") ||
                lower.contains("expected") || lower.contains("fetch first") -> "nonFastForward"
            else -> "commandFailed"
        }
    }

    private fun redact(message: String, args: Map<String, Any?>): String {
        val token = args.str("token")
        if (token.isEmpty()) return message
        return message.replace(token, "***")
    }
}
