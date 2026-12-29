# Linking AI tools to a working directory

A compiler started by an agent can run inside a project and write to a shared cache elsewhere. A working-directory match gives you a way to find that build in [Storage](storage.md). The folder scans independently measure space still allocated to the project. Compare both before deciding what to investigate.

## Enable linking for one project

On macOS or Linux open **Storage → Overview → Build folders**. Choose **Add folder** if needed, select the project and open **Details → Link working directory**. Each folder has its own opt-in. A manual or scheduled scan alone leaves matching off.

The following example registers the current project, previews the change and then enables it. Use an existing registered alias in place of the first command if you already track that folder.

```sh
agentmeter storage folders add --path "$PWD" --alias Project --apply --json
agentmeter storage folders context --alias Project --working-directory on --json
agentmeter storage folders context --alias Project --working-directory on --apply --json
agentmeter storage folders list --json
```

Look for `workingDirectorySupported` and `workingDirectoryEnabled` on that folder's row. The enrollment checks the existing local folder's identity without enumerating its contents. The regular collector can start linking subsequent process samples. The first observed lifetime needs another matching poll before its write delta can be associated with the folder. Earlier measurements cannot be reconstructed.

Use the writers breakdown in Storage, or group recent activity by folder. Add `--labels` only when it is appropriate to see local names and aliases.

```sh
agentmeter storage writers --since 24h --by folder --labels --json
agentmeter storage folders history --alias Project --json
```

## Understand the evidence

- The writer must be a recognized AI client or a process linked to one through the sampled parent chain. Running a compiler from an independent shell inside the same project does not establish an AI relationship.
- The working directory must be the selected root or a subdirectory. A sibling with a similar name does not match. The observer checks the user, executable, parent and OS birth stamp around its observation. It verifies the selected directory identity and volume before accepting the context.
- macOS uses process metadata from libproc. Linux uses an owned process directory in procfs and requires the same mount namespace. Windows shows **Working directory unavailable**. The Windows process tree, transfer counts, [disk check](storage-audit.md) and [folder scans](storage-folders.md) work independently.
- Missing permissions, unsupported filesystems, renamed roots, process exits, PID reuse or a change of working directory can leave a write without a folder. The observer checks up to 512 eligible processes per poll and stops requesting more after about six milliseconds of matching work. A single system call can take longer. A program can change its working directory and change back between samples.
- A matched process can write across volumes or never write inside its working directory. A folder's measured growth can also come from people and other applications. This context cannot determine the destinations of individual writes, the bytes left behind by an agent or its share of SSD wear.

## Stop linking

Choose **Stop linking** in the folder details or run the following command.

```sh
agentmeter storage folders context --alias Project --working-directory off --apply --json
```

The next poll discards the mapping. AgentMeter keeps the selected root, alias and matching enrollment in the private folder settings. Only a local opaque enrollment ID goes into writer history. The directory observed for an individual process stays in memory during the check. No file contents, command arguments, environment variables or destination filenames are collected by this feature.

Stopping matching or removing the selected folder removes the lookup from its historical enrollment ID to its alias. Re-enabling creates a different ID. Previously generated exports remain unchanged. A different directory replacing the selected path also needs a new enrollment. Turn linking off and back on after checking the replacement. Folder scans and their schedules are separate controls.
