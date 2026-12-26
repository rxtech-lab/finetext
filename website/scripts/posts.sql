-- FineText on Turso / libSQL. Times are Unix seconds.
create table if not exists post_operations (
  owner_id text not null,
  request_id text collate nocase not null,
  operation text not null,
  platform text not null,
  post_id text collate nocase,
  result text check(result is null or json_valid(result)),
  reservation text,
  amount integer not null default 0,
  created_at real not null default (unixepoch('subsec')),
  primary key (owner_id, request_id)
);
create index if not exists post_history on post_operations(owner_id,post_id,created_at);
create index if not exists post_billing on post_operations(created_at) where reservation is not null;

create table if not exists oauth_sessions (
  state text primary key not null,
  owner_id text not null,
  platform text not null,
  encrypted text not null,
  ticket_hash text,
  expires_at integer not null default (unixepoch()+600)
);
create index if not exists oauth_expiry on oauth_sessions(expires_at);
create table if not exists oauth_accounts (
  owner_id text not null,
  platform text not null,
  account_id text not null,
  encrypted text not null,
  refresh_until integer not null default 0,
  primary key (owner_id,platform,account_id)
);

create table if not exists post_schedules (
  owner_id text not null,
  post_id text collate nocase not null,
  platform text not null,
  account_id text not null,
  encrypted text not null,
  due real not null,
  expires_at real not null,
  remaining integer not null,
  price integer not null,
  primary key (owner_id,post_id),
  foreign key (owner_id,platform,account_id) references oauth_accounts(owner_id,platform,account_id) on delete cascade
);
create index if not exists post_due on post_schedules(due);
create index if not exists schedule_account on post_schedules(owner_id,platform,account_id);

-- Atomic 1:1 association between a verified Medium publication receipt and a tracked local post.
create table if not exists medium_tracking_links (
  owner_id text not null,
  publication_key text collate nocase not null,
  post_id text collate nocase not null,
  account_id text not null,
  remote_id text not null,
  created_at real not null default (unixepoch('subsec')),
  primary key (owner_id, publication_key),
  unique (owner_id, post_id)
);
create index if not exists medium_tracking_post on medium_tracking_links(owner_id,post_id);

-- Atomic per-user and shared provider quota/circuit-breaker counters for external analytics providers.
create table if not exists provider_usage (
  provider text not null,
  scope text not null,
  window_key text not null,
  used integer not null default 0,
  blocked_until real not null default 0,
  primary key (provider, scope, window_key)
);
