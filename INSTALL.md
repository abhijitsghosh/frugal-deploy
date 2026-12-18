# Install Frugal

Frugal manages Azure Virtual Desktop and its cost from inside your own Azure
subscription. It runs under a managed identity in your tenant, and no client
secret is stored in the app.

## What you need

- **Owner** on the subscription. The install creates role assignments.
- **Global Administrator** in Entra ID, or **Application Administrator** and
  **Privileged Role Administrator** together. This is for the sign-in step.

One person can do the install and another the sign-in step. You don't need these
rights for day-to-day use.

## Install from the Azure Marketplace

1. Open Frugal in the Azure Marketplace and click **Get it now**.
2. Choose a subscription, a new resource group, a region and a name. The name
   becomes your address: `<name>.azurewebsites.net`.
3. Set an administrator name and password for the database, then create. It takes
   about 15 minutes.
4. Open the address. Frugal can take a few minutes to start the first time. It is
   locked and shows one command. Run it in
   [Azure Cloud Shell (Bash)](https://portal.azure.com/?feature.azureconsole.shell=bash#cloudshell)
   to turn on sign-in.
5. Go back to the address and sign in. You are the first Admin, so Frugal asks you
   to accept the [terms](https://frugal.run/tos) for your organisation.

## What gets deployed

Your resource group holds an App Service, a PostgreSQL database on a private
network, a key vault, a log workspace and a managed identity. Host pools and
session hosts go into a second group with the same name ending in `-avd`.
Microsoft bills these Azure resources to your subscription.

The sign-in step adds an Entra ID app registration with three roles: Admin,
Operator and Viewer.

## After installing

- **Add your team**: Entra admin center → Enterprise applications → Frugal →
  Users and groups. Assign people or groups to Admin, Operator or Viewer.
- **Cost data** syncs every night at 02:00 UTC. Azure's cost data can lag by up to
  72 hours, so the numbers build up over the first few days.
- **Host pools** appear for every subscription you enable on the Subscriptions page.

### Enable FSLogix profiles (one-time consent)

The deploy provisions an Azure Files profile storage account
(`frugalfsl…`, in the group whose name ends in `-avd`) with **Microsoft Entra Kerberos** — the
identity-based auth that lets Entra-joined session hosts mount profiles.
This needs a **single, one-time admin consent** for the storage account's
auto-created Kerberos app.

**Easiest:** in Frugal, expand a host pool — a **"Grant admin consent"** button
appears at the top of the provisioning view. Click it, approve in the Entra
prompt, done. (You must be a Global / Privileged Role / Cloud Application
admin — the deploying admin already qualifies.)

CLI fallback:

```bash
acct=$(az storage account list -g <your resource group>-avd \
  --query "[?starts_with(name,'frugalfsl')].name | [0]" -o tsv)
appId=$(az ad sp list --all \
  --query "[?contains(displayName,'$acct')].appId | [0]" -o tsv)
az ad app permission admin-consent --id "$appId"
```

Consent is **per storage account, once** — it never expires and isn't needed
again when you add users, hosts or pools. After that, turn FSLogix on per
host pool in Frugal (**Host Pools → expand a pool → FSLogix → Enable**); it
configures every host and grants assigned users profile access. **Reboot the
hosts** to apply (FSLogix mounts at logon; the Kerberos setting needs the
reboot).

## Manage an additional / landing-zone subscription

Frugal can create host pools in a **different subscription** than the one it runs
in — e.g. your AVD landing-zone subscription. The install above only grants
Frugal's managed identity rights on its own subscription, so grant it the same
scoped rights on each landing-zone subscription you want to manage:

```
az deployment sub create \
  --subscription <LANDING_ZONE_SUB_ID> --location <region> \
  --template-uri https://raw.githubusercontent.com/abhijitsghosh/frugal-deploy/main/landing-zone.json \
  --parameters managedIdentityPrincipalId=<principal id shown on the Subscriptions page> \
               fslogixStorageAccount=<globally-unique-name>
```

This grants the **same least-privilege grant** as the main install (Contributor +
an ABAC-constrained RBAC Administrator scoped to one resource group, plus
subscription Reader / Cost Management Reader — no Owner, no User Access
Administrator) and provisions that subscription's FSLogix storage + image gallery.

Then in Frugal: **Subscriptions → Discover** (the subscription appears once the
identity has Reader on it) → **Enable**. It's now selectable in the **Subscription**
dropdown when you **create a host pool**, so the pool + its session hosts land in
that landing-zone subscription.

## Upgrading

Run this in Azure Cloud Shell (Bash):

```
curl -sL https://frugal.run/upgrade.sh | bash
```

It replaces only the app. Your database and settings are kept. It works for
Marketplace installs and for installs made earlier with `install.sh`. Pin a version
with `--image-tag <version>`. If you have more than one Frugal, add `--app <name>`.

## Uninstall

Deleting the `-avd` group deletes the host pools, session hosts and user profiles
in it.

1. Delete the resource group you installed into and the one ending in `-avd`.
   If you installed with `install.sh`, run this instead:
   `az stack sub delete --name frugal --action-on-unmanage deleteAll --yes`
2. In Entra ID, delete the Frugal app registration.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| The install fails with a role assignment error | You are not Owner on the subscription. |
| The address shows an error just after the install | The first start can take about 5 minutes. Wait, then reload. |
| The sign-in command says you don't have permission | It needs the Entra ID roles listed under "What you need". |
| Sign-in works but every page says access denied | Your account has no Frugal role. An Admin can assign one under Enterprise applications. |
| Cost pages are empty on the first day | Azure's cost data can lag by up to 72 hours. The nightly sync fills it in. |
