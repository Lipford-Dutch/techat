# Changelog

What changed in each version of techat. The version is in `VERSION`.

## Unreleased

### Added

- Owners can pair installs with Link v1. Room members can link Cairn projects,
  see quiet activity and send a card or to-do with a team-only backlink.
  Restores pause connections by default.
- Personal access tokens get an `admin` scope for the owner's calls under
  `/api/admin`. It is off unless chosen, only an owner may give it, and it
  stops working if they stop being an owner. `start_agents` stays off unless
  chosen (#61).
- Rotating a personal access token: **Rotate** on the profile, or
  `techatctl token rotate`. `techatctl token add | list | rotate | revoke`
  and `mix techat.token` manage tokens from the command line (#61).
- A durable random `instance_id` (`inst_...`), kept in the database and shown
  in `/.well-known/techat.json` (#62).
- Outbound webhooks (Standard Webhooks 1.0) for `message.created`,
  `mention.created` and `work.updated`, managed by owners on **Connections**
  (`/admin`). Each has a `whsec_` signing secret and an SSRF guard (public
  `https` only, unless private addresses are allowed for that webhook;
  link-local never). Delivery is tried three times (#61, #62).
- Inbound room alerts: `POST /hooks/alerts/:id`, signed or with a `tch_`
  token, posts a calm alert from onq, rapport, datum, penciled or any other
  app into one room, as an agent made for the endpoint (#62).
- `techatctl restore` and `mix techat.restore` pause outbound webhooks in the
  restored copy, so a staging copy never sends into sibling apps.
  `--keep-connections` leaves them as they were. Resume them on `/admin`,
  with `techatctl outbound resume`, or with `POST /api/admin/outbound/resume`
  (#62).
- A logger filter blanks every `tca_`, `tcp_`, `tcc_` and `tch_` token, and
  every `whsec_` secret, in any log line.

## 1.1.0

See `docs/PLAN.md` §6 and the pull requests merged up to #80.
