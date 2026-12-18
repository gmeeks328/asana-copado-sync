# Packaging and releasing

The sync ships as an **unlocked package** with no namespace, named *Asana Copado Sync*, built from
`force-app`. Customers install it from a link with clicks, can see and change every component, and
can take later versions by installing a newer link.

## What customers should know about customizing

Every component is editable in the customer's org. Installing a newer version replaces the
package's own components (its classes, fields, tabs, permission sets and so on) with the new
version's, so edits made directly to them are lost on upgrade. Customers keep their changes by
adding their own components alongside (their own fields, flows, permission sets, layouts), or by
forking this repository and building their own package from it. Org data, the mapping records and
the Asana token are never touched by an upgrade.

## Prerequisites

- A **Dev Hub** org with *Dev Hub* and *Unlocked Packages and Second-Generation Managed Packages*
  switched on (Setup → Dev Hub). The package belongs to that Dev Hub for good: it cannot move to
  another one. Log into it now and then, since Salesforce can retire Developer Edition orgs that
  sit unused.
- The Salesforce CLI (`sf`), logged into the Dev Hub: `sf org login web --alias <dev hub alias>`.

## The Copado dependency

`sfdx-project.json` makes the package depend on **Copado Deployer**, aliased `Copado`. The alias
names the oldest Copado version the package is built and tested against, which is also the oldest
version a customer can install it on. Keep it at the oldest released Copado version that has every
Copado object and field the sync uses; raise it only when the sync starts using something newer.

## Releasing a version

1. Raise `versionNumber` in `sfdx-project.json` (`MAJOR.MINOR.PATCH.NEXT`) and set `versionName` and
   `versionDescription`. Bug fixes raise PATCH; new features raise MINOR.
2. Build a beta version:

   ```bash
   scripts/release.sh <dev hub alias>
   ```

   Salesforce installs Copado into a build org and runs every Apex test there, which takes 10 to 30
   minutes. The script prints the version id (`04t…`), its code coverage and the install links, and
   the CLI adds the version to `packageAliases`.
3. Install the beta in a sandbox from the sandbox link and check it: the **Asana Sync Setup** tab
   loads, a poll runs, and a change travels each way. A sandbox that already has the sync deployed
   from source can take the package over: the install adopts the existing components. Unschedule
   polling and the nightly check first (**Asana Sync Setup**), since Salesforce will not replace a
   scheduled class, and schedule them again afterwards.
4. Promote it, which needs at least 75% code coverage:

   ```bash
   scripts/release.sh <dev hub alias> --promote <04t version id>
   ```

   Only promoted versions install in production. A promoted version can never be deleted; a newer
   one supersedes it.
5. Update the install links in [INSTALL.md](INSTALL.md) and the README, and commit
   `sfdx-project.json`.

## Changing the package type later

An unlocked package cannot be converted to a managed one, and the package cannot move to another
Dev Hub. Either change means a new package. Customers would then move by installing the new package
and uninstalling the old one, much as Copado's own integrations moved from unmanaged to unlocked
packages.
