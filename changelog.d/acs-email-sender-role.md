### Security

- With `email_acs_enabled`, `ca-api`'s identity, `ca-workers`' own identity and the `integration`
  worker pool's identity now send email with a role this module defines,
  `Masterly email sender (<prefix>-<suffix>)`, in place of the built-in Communication and Email
  Service Owner. The role holds the three actions Microsoft documents for sending with a Microsoft
  Entra identity: `Microsoft.Communication/CommunicationServices/Read` and `/Write`, and
  `Microsoft.Communication/EmailServices/write`. It carries no `listKeys`, `regenerateKey` or
  `delete`, so an app identity can no longer read the Communication Service's access keys, rotate
  them or delete the service. The role is defined on, and assignable only within, the resource
  group the Communication Service lives in.
- Upgrade note: an install with `email_acs_enabled = true` defines the role and replaces each email
  grant in place, destroy then create, because a role change forces a new assignment. An email sent
  in the seconds between the two, or before Azure propagates the new grant, can be refused and
  succeed when retried; apply in a quiet window if invitation and verification emails matter to
  you. Defining the role needs `Microsoft.Authorization/roleDefinitions/write` (Owner or User Access
  Administrator, not Role Based Access Control Administrator), as the Key Vault roles already do;
  `scripts/preflight.sh --principal <object id>` reports it. An install with
  `email_acs_enabled = false` plans no change.
