# Restore cost settings or price history on a managed computer

Restore one existing backup on the reporting machine. The selected backup
determines which document changes. A **finance** backup replaces all saved
cost settings, including plans, entered bills, allocations, budgets and local
cost assumptions. A **price-history** backup replaces dated model prices.
The legacy price override file is separate.

## Grant access on the reporter

A costs grant can read backup metadata. A restore additionally requires
administrator enrollment and explicit permission on the reporter. Preview
the grant using the controller's ID.

```sh
agentmeter manage grant CONTROLLER_ID --role administrator --allow costs,costs-control,finance-restore --hours 1
```

A grant replaces all of that controller's earlier permissions. Adjust the
list before repeating the reviewed command with `--apply`. The restore
permission also requires permission to edit cost inputs.

## Review and apply from the controller

Use Fleet's **Cost backups** report or run the following commands with the
enrolled alias in place of `studio`. Choose an `id` from a fresh listing.

```sh
agentmeter manage inspect studio finance backups --source live --json
agentmeter manage preview studio restore-finance BACKUP_ID --json
agentmeter manage apply studio REQUEST_ID --apply --json
agentmeter manage status studio REQUEST_ID --json
```

The preview identifies the document, timestamp and visible changes. Finance
previews include configured energy, electricity and operating budgets plus
the paired idle and full CPU wattage when available. Restoring them changes
subsequent estimates. Existing power samples retain their original evidence. Account
identifiers, individual billing rows, project names, file paths and complete
documents stay on the reporting machine. Identical counts can hide private
changes. If those details matter, review the original file locally before
approving. Use only the request ID from your reviewed preview.

The reporter checks the full contents of both files, the selected backup,
and the destination's identity again under the local writer lock. Both
documents must already exist, pass validation and fit the 1 MiB limit.
Redirected directories, links and missing or damaged documents require
[local review](finance.md#configure-a-budget-and-local-costs).

Before replacing the file, the target saves and verifies a separate copy
of the existing document. A verified result includes
`financeReceipt.recoveryID`. Use that ID with a **new preview** to restore
the earlier settings. Request a fresh listing after permissions change.
After restoring price history, restart any running clients that cache those
prices. If the outcome is uncertain, check status and the target audit
before taking another action.
