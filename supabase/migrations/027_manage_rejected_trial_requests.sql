begin;

-- Apply only after verifying the canonical migration sequence, including 013–026.
-- Archive instead of deleting: preserve synchronization identity and legal evidence.
alter table public.hotel_trial_requests
  add column archived_at timestamptz,
  add column archived_by uuid,
  add constraint hotel_trial_archive_consistency check (
    (archived_at is null and archived_by is null) or
    (archived_at is not null and archived_by is not null and status = 'rejected')
  );

create function public.platform_admin_manage_rejected_trial_request(_id uuid, _action text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not private.is_platform_admin() then
    raise exception 'Platform administrator MFA required' using errcode = '42501';
  end if;
  if _action = 'reopen' then
    update public.hotel_trial_requests
      set status = 'pending', reviewed_at = null, reviewed_by = null
      where id = _id and status = 'rejected' and archived_at is null
        and hotel_id is null and activated_at is null;
  elsif _action = 'archive' then
    update public.hotel_trial_requests
      set archived_at = clock_timestamp(), archived_by = auth.uid()
      where id = _id and status = 'rejected' and archived_at is null
        and hotel_id is null and activated_at is null;
  elsif _action = 'restore' then
    update public.hotel_trial_requests
      set archived_at = null, archived_by = null
      where id = _id and status = 'rejected' and archived_at is not null
        and hotel_id is null and activated_at is null;
  else
    raise exception 'Invalid request management action' using errcode = '22023';
  end if;
  if not found then
    raise exception 'Trial request state changed; refresh the list' using errcode = '22023';
  end if;
  insert into public.audit_logs(actor_id, actor_id_snapshot, action, entity_table, entity_id)
    values (auth.uid(), auth.uid(), _action, 'hotel_trial_requests', _id::text);
end;
$$;

create function public.platform_admin_rejected_trial_requests(_archived boolean, _offset integer default 0)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_platform_admin() then
    raise exception 'Platform administrator MFA required' using errcode = '42501';
  end if;
  if _archived is null or _offset is null or _offset < 0 then
    raise exception 'Invalid request filter' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'total', (select count(*) from public.hotel_trial_requests
      where status = 'rejected' and (archived_at is not null) = _archived),
    'requests', (select coalesce(jsonb_agg(to_jsonb(r) order by r.submitted_at desc,r.id),'[]'::jsonb)
      from (select id, submitted_at, contact_name, hotel_name, contact_role, email, phone, status, archived_at
        from public.hotel_trial_requests where status = 'rejected'
          and (archived_at is not null) = _archived
        order by submitted_at desc,id limit 25 offset _offset) r)
  );
end;
$$;

revoke all on function public.platform_admin_manage_rejected_trial_request(uuid,text),
  public.platform_admin_rejected_trial_requests(boolean,integer) from public, anon, authenticated, service_role;
grant execute on function public.platform_admin_manage_rejected_trial_request(uuid,text),
  public.platform_admin_rejected_trial_requests(boolean,integer) to authenticated;

commit;
