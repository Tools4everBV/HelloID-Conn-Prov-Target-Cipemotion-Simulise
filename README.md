# HelloID-Conn-Prov-Target-Cipemotion-Simulise

> [!IMPORTANT]
> This repository contains the connector and configuration code only. The implementer is responsible to acquire the connection details such as username, password, certificate, etc. You might even need to sign a contract or agreement with the supplier before implementing this connector. Please contact the client's application manager to coordinate the connector requirements.

<p align="center">
  <img src="">
</p>

## Table of contents

- [HelloID-Conn-Prov-Target-Cipemotion-Simulise](#helloid-conn-prov-target-cipemotion-simulise)
  - [Table of contents](#table-of-contents)
  - [Introduction](#introduction)
  - [Supported features](#supported-features)
  - [Getting started](#getting-started)
    - [HelloID Icon URL](#helloid-icon-url)
    - [Requirements](#requirements)
    - [Connection settings](#connection-settings)
    - [Correlation configuration](#correlation-configuration)
    - [Field mapping](#field-mapping)
    - [Account Reference](#account-reference)
  - [Remarks](#remarks)
    - [Accounts are created inactive](#accounts-are-created-inactive)
    - [Create or update on external\_id](#create-or-update-on-external_id)
    - [Existing accounts need an external\_id](#existing-accounts-need-an-external_id)
    - [Role is set on create only](#role-is-set-on-create-only)
    - [Delete archives the account](#delete-archives-the-account)
    - [Deleted accounts are restored only by enable](#deleted-accounts-are-restored-only-by-enable)
    - [Update sends only changed fields](#update-sends-only-changed-fields)
    - [Rate limit](#rate-limit)
    - [Invalid TenantId gives an empty error](#invalid-tenantid-gives-an-empty-error)
    - [Entitlement import](#entitlement-import)
    - [Governance reconciliation](#governance-reconciliation)
  - [Development resources](#development-resources)
    - [API endpoints](#api-endpoints)
    - [API documentation](#api-documentation)
  - [Getting help](#getting-help)
  - [HelloID docs](#helloid-docs)

## Introduction

_HelloID-Conn-Prov-Target-Cipemotion-Simulise_ is a _target_ connector. _Simulise_ by _Cipemotion_ provides the Simulise HelloID API, a REST API that this connector uses to manage student accounts in Simulise.

## Supported features

The following features are available:

| Feature                                   | Supported | Actions                                 | Remarks                                |
| ----------------------------------------- | --------- | --------------------------------------- | -------------------------------------- |
| **Account Lifecycle**                     | ✅         | Create, Update, Enable, Disable, Delete | Delete archives the account            |
| **Permissions**                           | ❌         | -                                       |                                        |
| **Resources**                             | ❌         | -                                       |                                        |
| **Entitlement Import: Accounts**          | ✅         | -                                       |                                        |
| **Entitlement Import: Permissions**       | ❌         | -                                       |                                        |
| **Governance Reconciliation Resolutions** | ✅         | -                                       | Disable and delete need no person data |

## Getting started

### HelloID Icon URL
URL of the icon used for the HelloID Provisioning target system.
```
https://raw.githubusercontent.com/Tools4everBV/HelloID-Conn-Prov-Target-Cipemotion-Simulise/refs/heads/main/Icon.png
```

### Requirements

- **Tenant ID and bearer token**:<br>
  The ID of the Simulise tenant and a bearer token for it. The customer requests both from Simulise. The token is issued per tenant and does not expire.
- **Student role**:<br>
  The name of the student role: its `display_name` in `GET /helloid/tenants/{tenantId}/roles`. The field mapping ships without a value: fill in the name as the fixed value of the `role` field before the first enforcement. Simulise refuses a create without a valid role.
- **Microsoft Active Directory target system**:<br>
  The default field mapping takes `email` from the `mail` account field of the Microsoft Active Directory target system. Share that field with this target system, or change the mapping of `email`. Simulise requires an email address, so a person without one can't be created until it's there.
- **Correlation**:<br>
  Correlation must be enabled on `external_id`. See [Create or update on external_id](#create-or-update-on-external_id).

The connector runs on the cloud agent and on the on-premises agent. Simulise needs no IP whitelisting.

### Connection settings

The following settings are required to connect to the API.

| Setting  | Description                                                                                   | Mandatory |
| -------- | --------------------------------------------------------------------------------------------- | --------- |
| BaseUrl  | The URL of the Simulise API, without a path. Default (production): `https://api.simulise.app` | Yes       |
| TenantId | The ID (UUID) of the Simulise tenant, issued by Simulise                                      | Yes       |
| Token    | The bearer token for the tenant, issued by Simulise                                           | Yes       |

The connector calls `{BaseUrl}/helloid/tenants/{TenantId}/...`. For a test environment, Simulise provides another BaseUrl.

### Correlation configuration

The correlation configuration is used to specify which properties will be used to match an existing account within _Simulise_ to a person in _HelloID_.

| Setting                   | Value                             |
| ------------------------- | --------------------------------- |
| Enable correlation        | `True`                            |
| Person correlation field  | `PersonContext.Person.ExternalId` |
| Account correlation field | `external_id`                     |

Simulise can only look up an account on `external_id`. With another account correlation field, the create action fails with an error that says so.

> [!TIP]
> _For more information on correlation, please refer to our correlation [documentation](https://docs.helloid.com/en/provisioning/target-systems/powershell-v2-target-systems/correlation.html) pages_.

### Field mapping

The field mapping can be imported by using the _fieldMapping.json_ file.

### Account Reference

The account reference is populated with the `id` property (a UUID) from _Simulise_.

## Remarks

### Accounts are created inactive
The create action sends `active` = `false` in the same call that creates the account. The enable action sets `active` to `true`, the disable action sets it to `false`, which archives the account in Simulise.

### Create or update on external_id
Simulise creates an account, or updates and restores the existing account with the same `external_id`. With correlation enabled, the connector first looks up the account on `external_id` and correlates when it exists. **Keep correlation enabled.** Without correlation, the create action still sends the create call (as HelloID expects), and Simulise then updates the existing account with the same `external_id` and makes it inactive, instead of creating a new account.

### Existing accounts need an external_id
An existing Simulise account without `external_id` can't be found by correlation, and HelloID then creates a second account. Before the first enforcement, make sure existing accounts have their `external_id` filled in the same format as in HelloID, including any leading zeros.

### Role is set on create only
`role` is sent when the account is created, and never on update. A role changed in Simulise is not corrected by HelloID; other rights are managed in Simulise itself.

### Delete archives the account
Simulise has no hard delete. The delete action archives the account; its class assignment and portfolio data are kept. When the person returns, the create action correlates the account on `external_id` again and the enable action makes it active. A `404` on delete counts as already deleted.

### Deleted accounts are restored only by enable
When a person returns after their account was deleted, the create action finds the account on `external_id` and correlates it without changing it. Only the enable action makes the account active again. If the person doesn't get account access, the account stays in the state the delete action left it in.

Simulise hasn't confirmed whether a delete only archives a student account (the same as `active` = `false`) or soft-deletes it. A soft-deleted account is no longer in the user list (`GET /users`), so it's also missing from the entitlement import. If a delete soft-deletes, an account without account access stays soft-deleted, and it isn't known how Simulise treats such an account. The API has no field that shows whether an account is deleted, so the connector can't tell a deleted account from a blocked one.

### Update sends only changed fields
The update action compares the account in Simulise with the field mapping (case-sensitive) and sends only the changed fields.

### Rate limit
Simulise allows 1200 requests per minute. On a `429` the connector waits for the `Retry-After` header (5 seconds when it's missing) and retries, at most 3 times, and only while the action stays within HelloID's 30-second limit. Otherwise the action fails with the API's message in the audit log, and it can be retried.

### Invalid TenantId gives an empty error
An unknown `TenantId` gives a `404` with an empty message, so the create action fails with `Error: { "message": "" }` and the other actions report the account as not found. Check the `TenantId` when you see these errors.

### Entitlement import
The account import reads the users from `GET /users`, 100 per page. A preview only reads the first page. The `UserName` is the email address, or the `external_id` when the email address is empty. The `DisplayName` is the first name and last name.

### Governance reconciliation
The disable and delete actions need no person or mapped data, so they work the same when started from a reconciliation resolution.

## Development resources

### API endpoints

The following endpoints are used by the connector

| Endpoint                                                   | HTTP Method        | Description                                                      |
| ---------------------------------------------------------- | ------------------ | ---------------------------------------------------------------- |
| /helloid/tenants/{tenantId}/users                          | GET, POST          | List users (import), create or update a user                     |
| /helloid/tenants/{tenantId}/users/external-id/{externalId} | GET                | Look up a user on `external_id` (correlation)                    |
| /helloid/tenants/{tenantId}/users/{userId}                 | GET, PATCH, DELETE | Retrieve, update, enable or disable, and delete (archive) a user |

`GET /helloid/tenants/{tenantId}/roles` lists the roles; `role` takes a role's name (`display_name`). The connector itself doesn't call this endpoint.

### API documentation

The API documentation is not publicly available; ask Simulise for it.

## Getting help

> [!TIP]
> _For more information on how to configure a HelloID PowerShell connector, please refer to our [documentation](https://docs.helloid.com/en/provisioning/target-systems/powershell-v2-target-systems.html) pages_.

## HelloID docs

The official HelloID documentation can be found at: https://docs.helloid.com/
