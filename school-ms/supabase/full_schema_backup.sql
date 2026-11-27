-- =============================================================================
-- SCHOOL MANAGEMENT SYSTEM - FULL MASTER DATABASE SCHEMA BACKUP
-- Generated: 2026-11-27T20:46:45.819Z
-- Contains: Core Schema, Triggers, RLS Policies, RPCs, Security, & Major Features
-- =============================================================================


-- -----------------------------------------------------------------------------
-- MIGRATION: 20261022000001_core_schema.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- School Management System — Migration 1: core schema
-- -----------------------------------------------------------------------------
-- Design rules
--  * Every school-owned table carries school_id.
--  * Child tables reference parents with COMPOSITE foreign keys (child_id, school_id)
--    -> (id, school_id). This makes it physically impossible to link a record to a
--    class/subject/student/semester belonging to a different school, even if a
--    caller forges IDs in an API request.
--  * Nothing is hard-deleted that billing or audit depends on; statuses are used.
-- =============================================================================

create extension if not exists pg_trgm with schema extensions;

-- Private schema: helper functions used by RLS/triggers. NOT exposed via the API.
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- Platform level
-- -----------------------------------------------------------------------------
create table public.platform_settings (
  id                 boolean primary key default true check (id),   -- singleton row
  price_per_student  numeric(10,2) not null default 5.00 check (price_per_student >= 0),
  currency           text not null default 'GHS' check (currency ~ '^[A-Z]{3}$'),
  billing_due_days   integer not null default 30 check (billing_due_days between 0 and 365),
  void_grace_days    integer not null default 14 check (void_grace_days between 0 and 90),
  updated_at         timestamptz not null default now(),
  updated_by         uuid references auth.users(id) on delete set null
);
-- Configuration default (GH₵2 per registered student per semester). Not demo data.
insert into public.platform_settings (id) values (true) on conflict (id) do nothing;

create table public.platform_admins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  email      text,
  full_name  text not null default '' check (char_length(full_name) <= 120),
  phone      text check (phone is null or char_length(phone) <= 30),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index profiles_email_idx on public.profiles (lower(email));

-- -----------------------------------------------------------------------------
-- Schools & membership
-- -----------------------------------------------------------------------------
create table public.schools (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(btrim(name)) between 2 and 150),
  code       text not null unique check (code ~ '^[a-z0-9][a-z0-9-]{1,39}$'),
  status     text not null default 'active' check (status in ('pending','active','suspended','inactive')),
  email      text check (email is null or char_length(email) <= 150),
  phone      text check (phone is null or char_length(phone) <= 30),
  address    text check (address is null or char_length(address) <= 300),
  region     text check (region is null or char_length(region) <= 80),
  motto      text check (motto is null or char_length(motto) <= 150),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.school_memberships (
  id         uuid primary key default gen_random_uuid(),
  school_id  uuid not null references public.schools(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  role       text not null check (role in ('headmaster','teacher')),
  status     text not null default 'active' check (status in ('active','disabled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, user_id),
  -- second FK lets the REST API embed the member's profile (name/email)
  foreign key (user_id) references public.profiles(id) on delete cascade
);
create index school_memberships_user_idx on public.school_memberships (user_id);

-- -----------------------------------------------------------------------------
-- Academic calendar
-- -----------------------------------------------------------------------------
create table public.academic_years (
  id         uuid primary key default gen_random_uuid(),
  school_id  uuid not null references public.schools(id) on delete cascade,
  name       text not null check (char_length(btrim(name)) between 1 and 40),
  starts_on  date not null,
  ends_on    date not null,
  is_current boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_on > starts_on),
  unique (school_id, name),
  unique (id, school_id)
);
create unique index academic_years_one_current on public.academic_years (school_id) where is_current;

create table public.semesters (
  id                    uuid primary key default gen_random_uuid(),
  school_id             uuid not null references public.schools(id) on delete cascade,
  academic_year_id      uuid not null,
  name                  text not null check (char_length(btrim(name)) between 1 and 40),
  starts_on             date not null,
  ends_on               date not null,
  registration_deadline date,
  status                text not null default 'open' check (status in ('planned','open','closed')),
  is_current            boolean not null default false,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  check (ends_on > starts_on),
  check (registration_deadline is null or registration_deadline between starts_on and ends_on),
  foreign key (academic_year_id, school_id) references public.academic_years(id, school_id) on delete restrict,
  unique (academic_year_id, name),
  unique (id, school_id)
);
create unique index semesters_one_current on public.semesters (school_id) where is_current;
create index semesters_school_idx on public.semesters (school_id);

-- -----------------------------------------------------------------------------
-- Classes, subjects, teacher assignments
-- -----------------------------------------------------------------------------
create table public.classes (
  id          uuid primary key default gen_random_uuid(),
  school_id   uuid not null references public.schools(id) on delete cascade,
  name        text not null check (char_length(btrim(name)) between 1 and 60),
  section     text check (section is null or char_length(btrim(section)) between 1 and 20),
  level_order integer not null default 0 check (level_order between 0 and 1000),
  capacity    integer check (capacity is null or capacity between 1 and 1000),
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (id, school_id)
);
create unique index classes_unique_name on public.classes (school_id, lower(name), lower(coalesce(section, '')));

create table public.subjects (
  id         uuid primary key default gen_random_uuid(),
  school_id  uuid not null references public.schools(id) on delete cascade,
  name       text not null check (char_length(btrim(name)) between 1 and 80),
  code       text check (code is null or code ~ '^[A-Za-z0-9-]{1,15}$'),
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, school_id)
);
create unique index subjects_unique_name on public.subjects (school_id, lower(name));

-- subject_id IS NULL  -> class teacher (homeroom) assignment
-- subject_id NOT NULL -> subject teacher for that class
create table public.teacher_assignments (
  id         uuid primary key default gen_random_uuid(),
  school_id  uuid not null,
  teacher_id uuid not null,
  class_id   uuid not null,
  subject_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.school_memberships(school_id, user_id) on delete cascade,
  foreign key (teacher_id) references public.profiles(id) on delete cascade,
  foreign key (class_id, school_id)  references public.classes(id, school_id)  on delete cascade,
  foreign key (subject_id, school_id) references public.subjects(id, school_id) on delete cascade
);
create unique index teacher_assignments_class_teacher_uq
  on public.teacher_assignments (teacher_id, class_id) where subject_id is null;
create unique index teacher_assignments_subject_uq
  on public.teacher_assignments (teacher_id, class_id, subject_id) where subject_id is not null;
create index teacher_assignments_class_idx on public.teacher_assignments (class_id, subject_id);
create index teacher_assignments_school_idx on public.teacher_assignments (school_id);

-- -----------------------------------------------------------------------------
-- Students
-- -----------------------------------------------------------------------------
create table public.students (
  id                    uuid primary key default gen_random_uuid(),
  school_id             uuid not null references public.schools(id) on delete cascade,
  admission_number      text not null check (admission_number ~ '^[A-Za-z0-9/_.-]{1,30}$'),
  first_name            text not null check (char_length(btrim(first_name)) between 1 and 60),
  last_name             text not null check (char_length(btrim(last_name)) between 1 and 60),
  other_names           text check (other_names is null or char_length(other_names) <= 80),
  gender                text check (gender is null or gender in ('male','female')),
  date_of_birth         date check (date_of_birth is null or date_of_birth > date '1900-01-01'),
  current_class_id      uuid,
  enrollment_status     text not null default 'active'
                        check (enrollment_status in ('active','suspended','withdrawn','transferred_out','graduated')),
  admission_date        date not null default current_date,
  guardian_name         text check (guardian_name is null or char_length(guardian_name) <= 120),
  guardian_relationship text check (guardian_relationship is null or char_length(guardian_relationship) <= 40),
  guardian_phone        text check (guardian_phone is null or guardian_phone ~ '^[0-9+() -]{7,20}$'),
  guardian_email        text check (guardian_email is null or guardian_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  address               text check (address is null or char_length(address) <= 300),
  notes                 text check (notes is null or char_length(notes) <= 1000),
  search_text           text generated always as (
                          lower(first_name || ' ' || coalesce(other_names, '') || ' ' || last_name || ' ' || admission_number)
                        ) stored,
  created_by            uuid references auth.users(id) on delete set null,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  foreign key (current_class_id, school_id) references public.classes(id, school_id) on delete restrict,
  unique (id, school_id)
);
-- Duplicate prevention
create unique index students_admission_uq on public.students (school_id, upper(admission_number));
create unique index students_identity_uq on public.students (school_id, lower(btrim(first_name)), lower(btrim(last_name)), date_of_birth)
  where date_of_birth is not null;
create index students_class_idx on public.students (school_id, current_class_id);
create index students_search_trgm on public.students using gin (search_text extensions.gin_trgm_ops);

create table public.student_class_history (
  id            uuid primary key default gen_random_uuid(),
  school_id     uuid not null references public.schools(id) on delete cascade,
  student_id    uuid not null references public.students(id) on delete cascade,
  from_class_id uuid references public.classes(id) on delete set null,
  to_class_id   uuid references public.classes(id) on delete set null,
  reason        text check (reason is null or char_length(reason) <= 300),
  moved_by      uuid references auth.users(id) on delete set null,
  moved_at      timestamptz not null default now()
);
create index student_class_history_student_idx on public.student_class_history (student_id, moved_at desc);

-- Semester registration = the billing basis. One row per student per semester.
create table public.student_enrollments (
  id                uuid primary key default gen_random_uuid(),
  school_id         uuid not null,
  student_id        uuid not null,
  semester_id       uuid not null,
  class_id          uuid not null,
  status            text not null default 'registered'
                    check (status in ('registered','withdrawn','transferred_out','voided')),
  is_late           boolean not null default false,
  registered_at     timestamptz not null default now(),
  registered_by     uuid references auth.users(id) on delete set null,
  status_changed_at timestamptz,
  status_reason     text check (status_reason is null or char_length(status_reason) <= 300),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  foreign key (student_id, school_id)  references public.students(id, school_id)  on delete cascade,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  foreign key (class_id, school_id)    references public.classes(id, school_id)   on delete restrict,
  unique (student_id, semester_id)
);
create index student_enrollments_semester_idx on public.student_enrollments (semester_id, status);
create index student_enrollments_class_idx on public.student_enrollments (class_id, semester_id);

-- -----------------------------------------------------------------------------
-- Attendance
-- -----------------------------------------------------------------------------
create table public.attendance_sessions (
  id              uuid primary key default gen_random_uuid(),
  school_id       uuid not null,
  class_id        uuid not null,
  attendance_date date not null,
  status          text not null default 'draft' check (status in ('draft','submitted')),
  taken_by        uuid references auth.users(id) on delete set null,
  submitted_at    timestamptz,
  notes           text check (notes is null or char_length(notes) <= 500),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  foreign key (class_id, school_id) references public.classes(id, school_id) on delete cascade,
  unique (class_id, attendance_date),
  unique (id, school_id)
);
create index attendance_sessions_school_date_idx on public.attendance_sessions (school_id, attendance_date);

create table public.attendance_records (
  id              uuid primary key default gen_random_uuid(),
  school_id       uuid not null,
  session_id      uuid not null,
  student_id      uuid not null,
  class_id        uuid not null,
  attendance_date date not null,
  status          text not null check (status in ('present','absent','late','excused')),
  note            text check (note is null or char_length(note) <= 300),
  recorded_by     uuid references auth.users(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  foreign key (session_id, school_id) references public.attendance_sessions(id, school_id) on delete cascade,
  foreign key (student_id, school_id) references public.students(id, school_id) on delete cascade,
  foreign key (class_id, school_id)   references public.classes(id, school_id)  on delete cascade,
  -- No duplicate attendance for the same student, class and date
  unique (student_id, class_id, attendance_date)
);
create index attendance_records_session_idx on public.attendance_records (session_id);
create index attendance_records_school_date_idx on public.attendance_records (school_id, attendance_date);

-- -----------------------------------------------------------------------------
-- Grading
-- -----------------------------------------------------------------------------
create table public.grading_scales (
  id         uuid primary key default gen_random_uuid(),
  school_id  uuid not null references public.schools(id) on delete cascade,
  name       text not null check (char_length(btrim(name)) between 1 and 60),
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, name),
  unique (id, school_id)
);
create unique index grading_scales_one_default on public.grading_scales (school_id) where is_default;

create table public.grading_scale_bands (
  id          uuid primary key default gen_random_uuid(),
  school_id   uuid not null,
  scale_id    uuid not null,
  min_score   numeric(5,2) not null check (min_score between 0 and 100),
  max_score   numeric(5,2) not null check (max_score between 0 and 100),
  grade       text not null check (char_length(btrim(grade)) between 1 and 10),
  remark      text check (remark is null or char_length(remark) <= 60),
  grade_point numeric(4,2),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  check (min_score <= max_score),
  foreign key (scale_id, school_id) references public.grading_scales(id, school_id) on delete cascade,
  unique (scale_id, grade),
  unique (scale_id, min_score)
);

create table public.assessments (
  id              uuid primary key default gen_random_uuid(),
  school_id       uuid not null,
  semester_id     uuid not null,
  class_id        uuid not null,
  subject_id      uuid not null,
  name            text not null check (char_length(btrim(name)) between 1 and 80),
  category        text not null default 'class_score' check (category in ('class_score','exam','other')),
  max_score       numeric(6,2) not null check (max_score > 0 and max_score <= 1000),
  weight          numeric(5,2) not null check (weight >= 0 and weight <= 100),
  assessment_date date,
  created_by      uuid references auth.users(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  foreign key (class_id, school_id)    references public.classes(id, school_id)   on delete restrict,
  foreign key (subject_id, school_id)  references public.subjects(id, school_id)  on delete restrict,
  unique (semester_id, class_id, subject_id, name),
  unique (id, school_id)
);
create index assessments_lookup_idx on public.assessments (class_id, subject_id, semester_id);

create table public.scores (
  id            uuid primary key default gen_random_uuid(),
  school_id     uuid not null,
  assessment_id uuid not null,
  student_id    uuid not null,
  score         numeric(6,2) not null check (score >= 0),
  remark        text check (remark is null or char_length(remark) <= 200),
  entered_by    uuid references auth.users(id) on delete set null,
  updated_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  foreign key (assessment_id, school_id) references public.assessments(id, school_id) on delete cascade,
  foreign key (student_id, school_id)    references public.students(id, school_id)    on delete cascade,
  unique (assessment_id, student_id)
);
create index scores_student_idx on public.scores (student_id);

-- -----------------------------------------------------------------------------
-- Billing (school pays per registered student per semester)
-- -----------------------------------------------------------------------------
create table public.semester_billing (
  id                 uuid primary key default gen_random_uuid(),
  school_id          uuid not null,
  semester_id        uuid not null unique,
  student_count      integer not null default 0 check (student_count >= 0),
  price_per_student  numeric(10,2) not null check (price_per_student >= 0),
  currency           text not null default 'GHS',
  amount_due         numeric(12,2) generated always as (student_count * price_per_student) stored,
  amount_paid        numeric(12,2) not null default 0,
  balance            numeric(12,2) generated always as (student_count * price_per_student - amount_paid) stored,
  due_date           date,
  notes              text check (notes is null or char_length(notes) <= 500),
  last_calculated_at timestamptz,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  unique (id, school_id)
);
create index semester_billing_school_idx on public.semester_billing (school_id);

create table public.payments (
  id           uuid primary key default gen_random_uuid(),
  school_id    uuid not null,
  billing_id   uuid not null,
  amount       numeric(12,2) not null check (amount > 0),
  method       text not null check (method in ('cash','mobile_money','bank_transfer','cheque','card','other')),
  reference    text check (reference is null or char_length(reference) <= 100),
  paid_on      date not null default current_date,
  verification text not null default 'recorded_by_admin' check (verification in ('recorded_by_admin','provider_verified')),
  provider     text check (provider is null or char_length(provider) <= 50),
  notes        text check (notes is null or char_length(notes) <= 500),
  status       text not null default 'valid' check (status in ('valid','voided')),
  void_reason  text check (void_reason is null or char_length(void_reason) <= 300),
  voided_at    timestamptz,
  voided_by    uuid references auth.users(id) on delete set null,
  recorded_by  uuid references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  foreign key (billing_id, school_id) references public.semester_billing(id, school_id) on delete restrict
);
create index payments_billing_idx on public.payments (billing_id);
-- The same receipt/transaction reference cannot be recorded twice for the same method
create unique index payments_reference_uq on public.payments (method, lower(reference))
  where reference is not null and status = 'valid';

-- -----------------------------------------------------------------------------
-- Audit log (append-only; no FKs so history survives deletions)
-- -----------------------------------------------------------------------------
create table public.audit_logs (
  id          bigint generated always as identity primary key,
  school_id   uuid,
  actor_id    uuid,
  actor_role  text,
  action      text not null,
  entity_type text not null,
  entity_id   text,
  metadata    jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);
create index audit_logs_school_idx on public.audit_logs (school_id, created_at desc);
create index audit_logs_actor_idx on public.audit_logs (actor_id, created_at desc);
create index audit_logs_entity_idx on public.audit_logs (entity_type, entity_id);
create index audit_logs_created_idx on public.audit_logs (created_at desc);



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261022000002_functions_triggers.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 2: authorization helpers, integrity triggers, audit logging
-- All helpers live in schema "private" (not exposed through the REST API).
-- SECURITY DEFINER helpers always pin search_path = '' and fully-qualify names.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Authorization helpers (used by RLS policies)
-- -----------------------------------------------------------------------------
create or replace function private.is_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.platform_admins where user_id = (select auth.uid()));
$$;

-- Active membership with one of the roles, in a school that is ACTIVE.
create or replace function private.has_school_role(p_school_id uuid, p_roles text[])
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.school_memberships m
    join public.schools s on s.id = m.school_id
    where m.school_id = p_school_id
      and m.user_id = (select auth.uid())
      and m.status = 'active'
      and m.role = any (p_roles)
      and s.status = 'active'
  );
$$;

create or replace function private.is_headmaster(p_school_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.has_school_role(p_school_id, array['headmaster']);
$$;

create or replace function private.is_member(p_school_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.has_school_role(p_school_id, array['headmaster','teacher']);
$$;

-- Active membership regardless of school status (lets a headmaster of a suspended
-- school still read the school profile and its billing so they can settle it).
create or replace function private.is_member_any_school_status(p_school_id uuid, p_roles text[])
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.school_memberships m
    where m.school_id = p_school_id and m.user_id = (select auth.uid())
      and m.status = 'active' and m.role = any (p_roles)
  );
$$;

-- Teacher has ANY assignment (class teacher or subject teacher) for this class.
create or replace function private.teaches_class(p_class_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.teacher_assignments ta
    join public.school_memberships m on m.school_id = ta.school_id and m.user_id = ta.teacher_id
    join public.schools s on s.id = ta.school_id
    where ta.class_id = p_class_id
      and ta.teacher_id = (select auth.uid())
      and m.status = 'active' and m.role = 'teacher'
      and s.status = 'active'
  );
$$;

create or replace function private.teaches_subject(p_class_id uuid, p_subject_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.teacher_assignments ta
    join public.school_memberships m on m.school_id = ta.school_id and m.user_id = ta.teacher_id
    join public.schools s on s.id = ta.school_id
    where ta.class_id = p_class_id
      and ta.subject_id = p_subject_id
      and ta.teacher_id = (select auth.uid())
      and m.status = 'active' and m.role = 'teacher'
      and s.status = 'active'
  );
$$;

create or replace function private.class_school(p_class_id uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select school_id from public.classes where id = p_class_id;
$$;

create or replace function private.can_access_class(p_class_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_headmaster(private.class_school(p_class_id)) or private.teaches_class(p_class_id);
$$;

create or replace function private.can_manage_subject_grades(p_class_id uuid, p_subject_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_headmaster(private.class_school(p_class_id)) or private.teaches_subject(p_class_id, p_subject_id);
$$;

create or replace function private.can_grade_assessment(p_assessment_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select private.can_manage_subject_grades(a.class_id, a.subject_id)
    from public.assessments a where a.id = p_assessment_id
  ), false);
$$;

-- A teacher may see a student who is currently placed in one of their classes.
create or replace function private.can_access_student(p_student_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select private.is_headmaster(s.school_id)
        or (s.current_class_id is not null and private.teaches_class(s.current_class_id))
    from public.students s where s.id = p_student_id
  ), false);
$$;

create or replace function private.current_actor_role(p_school_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then 'system'
    when private.is_super_admin() then 'super_admin'
    else coalesce(
      (select m.role from public.school_memberships m
        where m.user_id = (select auth.uid()) and m.school_id = p_school_id limit 1),
      'unknown')
  end;
$$;

-- -----------------------------------------------------------------------------
-- Generic triggers
-- -----------------------------------------------------------------------------
create or replace function private.set_updated_at()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

create or replace function private.prevent_school_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.school_id is distinct from old.school_id then
    raise exception 'Records cannot be moved between schools' using errcode = '42501';
  end if;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array[
    'platform_settings','profiles','schools','school_memberships','academic_years','semesters',
    'classes','subjects','teacher_assignments','students','student_enrollments',
    'attendance_sessions','attendance_records','grading_scales','grading_scale_bands',
    'assessments','scores','semester_billing','payments']
  loop
    execute format('create trigger set_updated_at before update on public.%I
                    for each row execute function private.set_updated_at()', t);
  end loop;
  foreach t in array array[
    'school_memberships','academic_years','semesters','classes','subjects','teacher_assignments',
    'students','student_class_history','student_enrollments','attendance_sessions','attendance_records',
    'grading_scales','grading_scale_bands','assessments','scores','semester_billing','payments']
  loop
    execute format('create trigger prevent_school_change before update of school_id on public.%I
                    for each row execute function private.prevent_school_change()', t);
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- Auth integration: profile row for every auth user
-- -----------------------------------------------------------------------------
create or replace function private.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, new.email, coalesce(left(new.raw_user_meta_data ->> 'full_name', 120), ''))
  on conflict (id) do update set email = excluded.email;
  return new;
end $$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();

create or replace function private.handle_user_email_change()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.profiles set email = new.email where id = new.id;
  return new;
end $$;

create trigger on_auth_user_email_changed
  after update of email on auth.users
  for each row when (old.email is distinct from new.email)
  execute function private.handle_user_email_change();

-- -----------------------------------------------------------------------------
-- Schools: only super admins may change status/code; default grading scale
-- -----------------------------------------------------------------------------
create or replace function private.guard_school_update()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (new.status is distinct from old.status or new.code is distinct from old.code)
     and (select auth.uid()) is not null and not private.is_super_admin() then
    raise exception 'Only the platform super admin can change a school''s status or code' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger guard_school_update before update on public.schools
  for each row execute function private.guard_school_update();

create or replace function private.create_default_grading_scale()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_scale uuid;
begin
  insert into public.grading_scales (school_id, name, is_default)
  values (new.id, 'Default scale', true) returning id into v_scale;
  insert into public.grading_scale_bands (school_id, scale_id, min_score, max_score, grade, remark, grade_point) values
    (new.id, v_scale, 80, 100,   'A', 'Excellent',  4.0),
    (new.id, v_scale, 70, 79.99, 'B', 'Very good',  3.5),
    (new.id, v_scale, 60, 69.99, 'C', 'Good',       3.0),
    (new.id, v_scale, 50, 59.99, 'D', 'Credit',     2.5),
    (new.id, v_scale, 40, 49.99, 'E', 'Pass',       2.0),
    (new.id, v_scale, 0,  39.99, 'F', 'Fail',       0.0);
  return new;
end $$;

create trigger create_default_grading_scale after insert on public.schools
  for each row execute function private.create_default_grading_scale();

-- -----------------------------------------------------------------------------
-- Membership guards
-- -----------------------------------------------------------------------------
create or replace function private.guard_membership_update()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.user_id is distinct from old.user_id then
    raise exception 'Membership user cannot be changed' using errcode = '42501';
  end if;
  if new.role is distinct from old.role and (select auth.uid()) is not null and not private.is_super_admin() then
    raise exception 'Only the platform super admin can change a member''s role' using errcode = '42501';
  end if;
  if new.user_id = (select auth.uid()) and new.status = 'disabled' then
    raise exception 'You cannot disable your own account' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger guard_membership_update before update on public.school_memberships
  for each row execute function private.guard_membership_update();

create or replace function private.validate_teacher_assignment()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from public.school_memberships
    where school_id = new.school_id and user_id = new.teacher_id and role = 'teacher' and status = 'active'
  ) then
    raise exception 'Assignments can only be made to active teachers of this school' using errcode = '23514';
  end if;
  return new;
end $$;

create trigger validate_teacher_assignment before insert or update on public.teacher_assignments
  for each row execute function private.validate_teacher_assignment();

-- -----------------------------------------------------------------------------
-- Students: class transfer history + enrollment status propagation
-- -----------------------------------------------------------------------------
create or replace function private.validate_student()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.first_name := btrim(new.first_name);
  new.last_name := btrim(new.last_name);
  new.admission_number := upper(btrim(new.admission_number));
  if new.date_of_birth is not null and new.date_of_birth > current_date then
    raise exception 'Date of birth cannot be in the future' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    new.created_by := coalesce(new.created_by, (select auth.uid()));
  end if;
  return new;
end $$;

create trigger validate_student before insert or update on public.students
  for each row execute function private.validate_student();

create or replace function private.track_student_changes()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_current_semester uuid;
begin
  select id into v_current_semester from public.semesters where school_id = new.school_id and is_current;

  if new.current_class_id is distinct from old.current_class_id then
    insert into public.student_class_history (school_id, student_id, from_class_id, to_class_id, reason, moved_by)
    values (new.school_id, new.id, old.current_class_id, new.current_class_id,
            nullif(current_setting('app.transfer_reason', true), ''), (select auth.uid()));
    -- keep the current semester registration pointing at the new class
    if v_current_semester is not null and new.current_class_id is not null then
      update public.student_enrollments set class_id = new.current_class_id
      where student_id = new.id and semester_id = v_current_semester and status = 'registered';
    end if;
  end if;

  if new.enrollment_status is distinct from old.enrollment_status
     and new.enrollment_status in ('withdrawn','transferred_out')
     and v_current_semester is not null then
    -- The registration stays billable (see BILLING_POLICY.md) but is marked.
    update public.student_enrollments
       set status = new.enrollment_status, status_changed_at = now(),
           status_reason = coalesce(nullif(current_setting('app.transfer_reason', true), ''), 'Student ' || new.enrollment_status)
     where student_id = new.id and semester_id = v_current_semester and status = 'registered';
  end if;
  return new;
end $$;

create trigger track_student_changes after update on public.students
  for each row execute function private.track_student_changes();

-- -----------------------------------------------------------------------------
-- Enrollments: late flag, void grace period, immutability of key fields
-- -----------------------------------------------------------------------------
create or replace function private.validate_enrollment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_deadline date; v_grace int; v_status text;
begin
  if tg_op = 'INSERT' then
    select registration_deadline, status into v_deadline, v_status from public.semesters where id = new.semester_id;
    if v_status = 'closed' then
      raise exception 'Registration is closed for this semester' using errcode = '23514';
    end if;
    new.is_late := v_deadline is not null and (new.registered_at at time zone 'UTC')::date > v_deadline;
    new.registered_by := coalesce(new.registered_by, (select auth.uid()));
    if new.status <> 'registered' then
      raise exception 'New registrations must have status "registered"' using errcode = '23514';
    end if;
    return new;
  end if;

  if new.student_id <> old.student_id or new.semester_id <> old.semester_id or new.registered_at <> old.registered_at then
    raise exception 'Registration student, semester and date cannot be changed' using errcode = '42501';
  end if;
  if new.status is distinct from old.status then
    if new.status = 'voided' then
      select void_grace_days into v_grace from public.platform_settings where id;
      if now() > old.registered_at + make_interval(days => v_grace) and not private.is_super_admin() then
        raise exception 'Registrations can only be voided within % days of registration', v_grace using errcode = '23514';
      end if;
      if coalesce(btrim(new.status_reason), '') = '' then
        raise exception 'A reason is required to void a registration' using errcode = '23514';
      end if;
    end if;
    new.status_changed_at := now();
  end if;
  return new;
end $$;

create trigger validate_enrollment before insert or update on public.student_enrollments
  for each row execute function private.validate_enrollment();

-- -----------------------------------------------------------------------------
-- Attendance integrity
-- -----------------------------------------------------------------------------
create or replace function private.validate_attendance_session()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.attendance_date > current_date then
    raise exception 'Attendance cannot be recorded for a future date' using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and (new.class_id <> old.class_id or new.attendance_date <> old.attendance_date) then
    raise exception 'Attendance class and date cannot be changed' using errcode = '42501';
  end if;
  if new.status = 'submitted' and new.submitted_at is null then
    new.submitted_at := now();
  end if;
  return new;
end $$;

create trigger validate_attendance_session before insert or update on public.attendance_sessions
  for each row execute function private.validate_attendance_session();

create or replace function private.validate_attendance_record()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_session record;
begin
  select class_id, attendance_date into v_session from public.attendance_sessions where id = new.session_id;
  if v_session.class_id <> new.class_id or v_session.attendance_date <> new.attendance_date then
    raise exception 'Attendance record does not match its session' using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and (new.student_id <> old.student_id or new.class_id <> old.class_id
                          or new.attendance_date <> old.attendance_date) then
    raise exception 'Attendance student, class and date cannot be changed' using errcode = '42501';
  end if;
  if tg_op = 'INSERT' and not exists (
    select 1 from public.students s where s.id = new.student_id and s.current_class_id = new.class_id
  ) then
    raise exception 'Student is not in this class' using errcode = '23514';
  end if;
  new.recorded_by := coalesce((select auth.uid()), new.recorded_by);
  return new;
end $$;

create trigger validate_attendance_record before insert or update on public.attendance_records
  for each row execute function private.validate_attendance_record();

-- -----------------------------------------------------------------------------
-- Assessments & scores integrity
-- -----------------------------------------------------------------------------
create or replace function private.validate_assessment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_total numeric; v_max_existing numeric;
begin
  select coalesce(sum(weight), 0) into v_total
  from public.assessments
  where semester_id = new.semester_id and class_id = new.class_id and subject_id = new.subject_id
    and id <> new.id;
  if v_total + new.weight > 100 then
    raise exception 'Total assessment weight for this class and subject would be % (max 100)', v_total + new.weight
      using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' then
    if new.class_id <> old.class_id or new.subject_id <> old.subject_id or new.semester_id <> old.semester_id then
      raise exception 'Assessment class, subject and semester cannot be changed' using errcode = '42501';
    end if;
    select max(score) into v_max_existing from public.scores where assessment_id = new.id;
    if v_max_existing is not null and v_max_existing > new.max_score then
      raise exception 'Maximum mark cannot be lower than an existing score (%)', v_max_existing using errcode = '23514';
    end if;
  else
    new.created_by := coalesce(new.created_by, (select auth.uid()));
  end if;
  return new;
end $$;

create trigger validate_assessment before insert or update on public.assessments
  for each row execute function private.validate_assessment();

create or replace function private.validate_score()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_a record;
begin
  select max_score, class_id, semester_id into v_a from public.assessments where id = new.assessment_id;
  if new.score < 0 or new.score > v_a.max_score then
    raise exception 'Score must be between 0 and %', v_a.max_score using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and (new.assessment_id <> old.assessment_id or new.student_id <> old.student_id) then
    raise exception 'Score student and assessment cannot be changed' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.students s
    where s.id = new.student_id
      and (s.current_class_id = v_a.class_id
           or exists (select 1 from public.student_enrollments e
                      where e.student_id = s.id and e.semester_id = v_a.semester_id
                        and e.class_id = v_a.class_id and e.status <> 'voided'))
  ) then
    raise exception 'Student is not in the assessment''s class' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    new.entered_by := coalesce((select auth.uid()), new.entered_by);
  end if;
  new.updated_by := coalesce((select auth.uid()), new.updated_by);
  return new;
end $$;

create trigger validate_score before insert or update on public.scores
  for each row execute function private.validate_score();

-- -----------------------------------------------------------------------------
-- Billing: payments keep amount_paid in sync
-- -----------------------------------------------------------------------------
create or replace function private.sync_amount_paid()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_billing uuid := coalesce(new.billing_id, old.billing_id);
begin
  update public.semester_billing b
     set amount_paid = coalesce((select sum(amount) from public.payments p
                                 where p.billing_id = v_billing and p.status = 'valid'), 0)
   where b.id = v_billing;
  return null;
end $$;

create trigger sync_amount_paid after insert or update or delete on public.payments
  for each row execute function private.sync_amount_paid();

create or replace function private.stamp_platform_settings()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  new.updated_by := (select auth.uid());
  return new;
end $$;

create trigger stamp_platform_settings before update on public.platform_settings
  for each row execute function private.stamp_platform_settings();

-- -----------------------------------------------------------------------------
-- Audit logging
-- Never logs secrets: auth tables are not audited and the excluded keys strip
-- derived/noise columns. Metadata holds only the changed business fields.
-- -----------------------------------------------------------------------------
create or replace function private.audit_row_change()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_entity   text := coalesce(tg_argv[0], tg_table_name);
  v_old      jsonb;
  v_new      jsonb;
  v_row      jsonb;
  v_changes  jsonb := '{}'::jsonb;
  v_key      text;
  v_meta     jsonb;
  v_school   uuid;
  v_action   text;
  v_excluded text[] := array['created_at','updated_at','search_text','last_calculated_at'];
begin
  if tg_op in ('UPDATE','DELETE') then v_old := to_jsonb(old) - v_excluded; end if;
  if tg_op in ('INSERT','UPDATE') then v_new := to_jsonb(new) - v_excluded; end if;
  v_row := coalesce(v_new, v_old);

  if tg_op = 'UPDATE' then
    for v_key in select jsonb_object_keys(v_new) loop
      if (v_new -> v_key) is distinct from (v_old -> v_key) then
        v_changes := v_changes || jsonb_build_object(v_key, jsonb_build_object('old', v_old -> v_key, 'new', v_new -> v_key));
      end if;
    end loop;
    if v_changes = '{}'::jsonb then
      return new;  -- nothing meaningful changed
    end if;
    v_meta := jsonb_build_object('changes', v_changes);
  elsif tg_op = 'INSERT' then
    v_meta := jsonb_build_object('new', v_new);
  else
    v_meta := jsonb_build_object('old', v_old);
  end if;

  v_school := case when tg_table_name = 'schools' then (v_row ->> 'id')::uuid
                   else (v_row ->> 'school_id')::uuid end;

  v_action := v_entity || '.' || lower(case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end);
  if tg_table_name = 'schools' and tg_op = 'UPDATE' and v_changes ? 'status' then
    v_action := 'school.status_changed';
  elsif tg_table_name = 'students' and tg_op = 'UPDATE' and v_changes ? 'current_class_id' then
    v_action := 'student.class_transferred';
  elsif tg_table_name = 'attendance_sessions' and v_new ->> 'status' = 'submitted'
        and (tg_op = 'INSERT' or v_changes ? 'status') then
    v_action := 'attendance.submitted';
  elsif tg_table_name = 'payments' and tg_op = 'UPDATE' and v_changes ? 'status' and v_new ->> 'status' = 'voided' then
    v_action := 'payment.voided';
  end if;

  insert into public.audit_logs (school_id, actor_id, actor_role, action, entity_type, entity_id, metadata)
  values (v_school, (select auth.uid()), private.current_actor_role(v_school), v_action, v_entity,
          v_row ->> case when tg_table_name = 'platform_admins' then 'user_id' else 'id' end, v_meta);
  return coalesce(new, old);
end $$;

do $$
declare r record;
begin
  for r in select * from (values
    ('schools','school','insert or update or delete'),
    ('school_memberships','membership','insert or update or delete'),
    ('platform_settings','platform_settings','update'),
    ('platform_admins','platform_admin','insert or delete'),
    ('academic_years','academic_year','insert or update or delete'),
    ('semesters','semester','insert or update or delete'),
    ('classes','class','insert or update or delete'),
    ('subjects','subject','insert or update or delete'),
    ('teacher_assignments','teacher_assignment','insert or update or delete'),
    ('students','student','insert or update or delete'),
    ('student_enrollments','enrollment','insert or update or delete'),
    ('attendance_sessions','attendance','insert or update or delete'),
    ('attendance_records','attendance_record','update or delete'),   -- initial marks are summarised on the session
    ('grading_scale_bands','grading_band','insert or update or delete'),
    ('assessments','assessment','insert or update or delete'),
    ('scores','score','insert or update or delete'),
    ('semester_billing','billing','insert or update or delete'),
    ('payments','payment','insert or update or delete')
  ) as t(tbl, entity, events)
  loop
    execute format('create trigger audit_%s after %s on public.%I for each row execute function private.audit_row_change(%L)',
                   r.tbl, r.events, r.tbl, r.entity);
  end loop;
end $$;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261022000003_rls_policies.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 3: privileges + Row Level Security
-- -----------------------------------------------------------------------------
--  * anon gets NOTHING on application tables.
--  * authenticated gets table privileges, but RLS decides which rows.
--  * Billing, payments, audit logs, history and platform admins are read-only
--    through the API; they change only via SECURITY DEFINER RPCs / triggers.
--  * Platform super admins manage schools, memberships, calendars and billing,
--    but deliberately do NOT get row access to student PII, attendance or grades
--    (they get aggregate counts through dedicated functions instead).
-- =============================================================================

-- ---------- privileges ------------------------------------------------------
revoke all on all tables in schema public from anon, public;
revoke all on all sequences in schema public from anon, public;
revoke all on all functions in schema private from public, anon;

grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
grant execute on all functions in schema private to authenticated, service_role;

-- read-only through the API
revoke insert, update, delete on public.audit_logs, public.semester_billing, public.payments,
  public.platform_admins, public.student_class_history from authenticated;
-- no hard deletes for records that billing/history depend on
revoke delete on public.schools, public.students, public.student_enrollments, public.school_memberships,
  public.attendance_sessions, public.attendance_records, public.platform_settings, public.profiles from authenticated;
revoke insert on public.platform_settings, public.profiles from authenticated;

-- ---------- enable RLS everywhere ------------------------------------------
-- (Not FORCE: SECURITY DEFINER helpers are owned by the migration owner and must
-- be able to read membership tables without recursing into these policies.)
do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- ---------- platform -------------------------------------------------------
create policy "settings readable by signed-in users" on public.platform_settings
  for select to authenticated using (true);
create policy "settings updatable by super admin" on public.platform_settings
  for update to authenticated using ((select private.is_super_admin())) with check ((select private.is_super_admin()));

create policy "platform admins visible to self and super admins" on public.platform_admins
  for select to authenticated using (user_id = (select auth.uid()) or (select private.is_super_admin()));

-- ---------- profiles -------------------------------------------------------
create policy "profiles: own, super admin, or headmaster of a shared school" on public.profiles
  for select to authenticated using (
    id = (select auth.uid())
    or (select private.is_super_admin())
    or exists (select 1 from public.school_memberships m
               where m.user_id = profiles.id and private.is_headmaster(m.school_id))
  );
create policy "profiles: users update their own" on public.profiles
  for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- ---------- schools --------------------------------------------------------
create policy "schools: super admin or member" on public.schools
  for select to authenticated using (
    (select private.is_super_admin()) or private.is_member_any_school_status(id, array['headmaster','teacher'])
  );
create policy "schools: super admin creates" on public.schools
  for insert to authenticated with check ((select private.is_super_admin()));
create policy "schools: super admin or own headmaster updates" on public.schools
  for update to authenticated
  using ((select private.is_super_admin()) or private.is_headmaster(id))
  with check ((select private.is_super_admin()) or private.is_headmaster(id));

-- ---------- memberships ----------------------------------------------------
create policy "memberships: own, headmaster of school, super admin" on public.school_memberships
  for select to authenticated using (
    user_id = (select auth.uid()) or private.is_headmaster(school_id) or (select private.is_super_admin())
  );
create policy "memberships: super admin inserts" on public.school_memberships
  for insert to authenticated with check ((select private.is_super_admin()));
create policy "memberships: headmaster manages teachers; super admin all" on public.school_memberships
  for update to authenticated
  using ((select private.is_super_admin()) or (private.is_headmaster(school_id) and role = 'teacher'))
  with check ((select private.is_super_admin()) or (private.is_headmaster(school_id) and role = 'teacher'));

-- ---------- academic years & semesters ------------------------------------
create policy "academic_years: members and super admin read" on public.academic_years
  for select to authenticated using (
    private.is_member(school_id)
    or private.is_member_any_school_status(school_id, array['headmaster'])  -- needed to read billing while suspended
    or (select private.is_super_admin()));
create policy "academic_years: headmaster insert" on public.academic_years
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "academic_years: headmaster update" on public.academic_years
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "academic_years: headmaster delete" on public.academic_years
  for delete to authenticated using (private.is_headmaster(school_id));

create policy "semesters: members and super admin read" on public.semesters
  for select to authenticated using (
    private.is_member(school_id)
    or private.is_member_any_school_status(school_id, array['headmaster'])  -- needed to read billing while suspended
    or (select private.is_super_admin()));
create policy "semesters: headmaster insert" on public.semesters
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "semesters: headmaster update" on public.semesters
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "semesters: headmaster delete" on public.semesters
  for delete to authenticated using (private.is_headmaster(school_id));

-- ---------- classes & subjects --------------------------------------------
create policy "classes: headmaster all rows, teacher assigned only" on public.classes
  for select to authenticated using (private.is_headmaster(school_id) or private.teaches_class(id));
create policy "classes: headmaster insert" on public.classes
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "classes: headmaster update" on public.classes
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "classes: headmaster delete" on public.classes
  for delete to authenticated using (private.is_headmaster(school_id));

create policy "subjects: headmaster all, teacher assigned only" on public.subjects
  for select to authenticated using (
    private.is_headmaster(school_id)
    or exists (select 1 from public.teacher_assignments ta
               where ta.subject_id = subjects.id and ta.teacher_id = (select auth.uid())
                 and private.is_member(ta.school_id))
  );
create policy "subjects: headmaster insert" on public.subjects
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "subjects: headmaster update" on public.subjects
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "subjects: headmaster delete" on public.subjects
  for delete to authenticated using (private.is_headmaster(school_id));

-- ---------- teacher assignments -------------------------------------------
create policy "assignments: headmaster or the teacher" on public.teacher_assignments
  for select to authenticated using (
    private.is_headmaster(school_id) or (teacher_id = (select auth.uid()) and private.is_member(school_id))
  );
create policy "assignments: headmaster insert" on public.teacher_assignments
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "assignments: headmaster update" on public.teacher_assignments
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "assignments: headmaster delete" on public.teacher_assignments
  for delete to authenticated using (private.is_headmaster(school_id));

-- ---------- students ------------------------------------------------------
create policy "students: headmaster, or teacher of the student's class" on public.students
  for select to authenticated using (
    private.is_headmaster(school_id)
    or (current_class_id is not null and private.teaches_class(current_class_id))
  );
create policy "students: headmaster insert" on public.students
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "students: headmaster update" on public.students
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

create policy "class history: headmaster or teacher of student" on public.student_class_history
  for select to authenticated using (private.is_headmaster(school_id) or private.can_access_student(student_id));

create policy "enrollments: headmaster, or teacher of the class" on public.student_enrollments
  for select to authenticated using (private.is_headmaster(school_id) or private.teaches_class(class_id));
create policy "enrollments: headmaster insert" on public.student_enrollments
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "enrollments: headmaster update" on public.student_enrollments
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- ---------- attendance ----------------------------------------------------
create policy "attendance sessions: headmaster or class teacher read" on public.attendance_sessions
  for select to authenticated using (private.is_headmaster(school_id) or private.teaches_class(class_id));
create policy "attendance sessions: headmaster or class teacher insert" on public.attendance_sessions
  for insert to authenticated with check (private.is_headmaster(school_id) or private.teaches_class(class_id));
create policy "attendance sessions: headmaster or class teacher update" on public.attendance_sessions
  for update to authenticated
  using (private.is_headmaster(school_id) or private.teaches_class(class_id))
  with check (private.is_headmaster(school_id) or private.teaches_class(class_id));

create policy "attendance records: headmaster or class teacher read" on public.attendance_records
  for select to authenticated using (private.is_headmaster(school_id) or private.teaches_class(class_id));
create policy "attendance records: headmaster or class teacher insert" on public.attendance_records
  for insert to authenticated with check (private.is_headmaster(school_id) or private.teaches_class(class_id));
create policy "attendance records: headmaster or class teacher update" on public.attendance_records
  for update to authenticated
  using (private.is_headmaster(school_id) or private.teaches_class(class_id))
  with check (private.is_headmaster(school_id) or private.teaches_class(class_id));

-- ---------- grading -------------------------------------------------------
create policy "grading scales: members read" on public.grading_scales
  for select to authenticated using (private.is_member(school_id));
create policy "grading scales: headmaster insert" on public.grading_scales
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "grading scales: headmaster update" on public.grading_scales
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "grading scales: headmaster delete" on public.grading_scales
  for delete to authenticated using (private.is_headmaster(school_id));

create policy "grading bands: members read" on public.grading_scale_bands
  for select to authenticated using (private.is_member(school_id));
create policy "grading bands: headmaster insert" on public.grading_scale_bands
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "grading bands: headmaster update" on public.grading_scale_bands
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "grading bands: headmaster delete" on public.grading_scale_bands
  for delete to authenticated using (private.is_headmaster(school_id));

create policy "assessments: headmaster or subject teacher read" on public.assessments
  for select to authenticated using (private.can_manage_subject_grades(class_id, subject_id) and private.is_member(school_id));
create policy "assessments: headmaster or subject teacher insert" on public.assessments
  for insert to authenticated with check (private.can_manage_subject_grades(class_id, subject_id) and private.is_member(school_id));
create policy "assessments: headmaster or subject teacher update" on public.assessments
  for update to authenticated
  using (private.can_manage_subject_grades(class_id, subject_id) and private.is_member(school_id))
  with check (private.can_manage_subject_grades(class_id, subject_id) and private.is_member(school_id));
create policy "assessments: headmaster or subject teacher delete" on public.assessments
  for delete to authenticated using (private.can_manage_subject_grades(class_id, subject_id) and private.is_member(school_id));

create policy "scores: headmaster or subject teacher read" on public.scores
  for select to authenticated using (private.can_grade_assessment(assessment_id) and private.is_member(school_id));
create policy "scores: headmaster or subject teacher insert" on public.scores
  for insert to authenticated with check (private.can_grade_assessment(assessment_id) and private.is_member(school_id));
create policy "scores: headmaster or subject teacher update" on public.scores
  for update to authenticated
  using (private.can_grade_assessment(assessment_id) and private.is_member(school_id))
  with check (private.can_grade_assessment(assessment_id) and private.is_member(school_id));
create policy "scores: headmaster or subject teacher delete" on public.scores
  for delete to authenticated using (private.can_grade_assessment(assessment_id) and private.is_member(school_id));

-- ---------- billing (read-only via API) -----------------------------------
create policy "billing: super admin or own headmaster" on public.semester_billing
  for select to authenticated using (
    (select private.is_super_admin()) or private.is_member_any_school_status(school_id, array['headmaster'])
  );
create policy "payments: super admin or own headmaster" on public.payments
  for select to authenticated using (
    (select private.is_super_admin()) or private.is_member_any_school_status(school_id, array['headmaster'])
  );

-- ---------- audit logs (read-only; role-scoped) ---------------------------
create policy "audit: role-scoped read" on public.audit_logs
  for select to authenticated using (
    (select private.is_super_admin())
    or (school_id is not null and private.is_headmaster(school_id))
    or actor_id = (select auth.uid())
  );



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261022000004_rpc_and_views.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 4: business RPCs, reporting functions, views
--  * SECURITY INVOKER functions run with the caller's RLS (preferred).
--  * SECURITY DEFINER is used only where an aggregate across RLS boundaries or a
--    write to a read-only table is required; each one checks authorization first.
-- =============================================================================

create or replace function private.class_label(p_name text, p_section text)
returns text language sql immutable set search_path = '' as $$
  select case when p_section is null or p_section = '' then p_name else p_name || ' ' || p_section end;
$$;
grant execute on function private.class_label(text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Session context: who am I?
-- ---------------------------------------------------------------------------
create or replace function public.my_context()
returns jsonb language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'user_id', (select auth.uid()),
    'is_super_admin', private.is_super_admin(),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = (select auth.uid())),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object(
        'membership_id', m.id, 'school_id', m.school_id, 'role', m.role, 'status', m.status,
        'school_name', s.name, 'school_code', s.code, 'school_status', s.status) order by s.name)
      from public.school_memberships m join public.schools s on s.id = m.school_id
      where m.user_id = (select auth.uid()) and m.status = 'active'
    ), '[]'::jsonb)
  );
$$;

-- ---------------------------------------------------------------------------
-- Academic calendar
-- ---------------------------------------------------------------------------
create or replace function public.set_current_semester(p_semester_id uuid)
returns void language plpgsql security invoker set search_path = '' as $$
declare v_school uuid; v_year uuid;
begin
  select school_id, academic_year_id into v_school, v_year from public.semesters where id = p_semester_id;
  if v_school is null or not private.is_headmaster(v_school) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  update public.semesters set is_current = false where school_id = v_school and is_current and id <> p_semester_id;
  update public.semesters set is_current = true, status = case when status = 'planned' then 'open' else status end
   where id = p_semester_id;
  update public.academic_years set is_current = false where school_id = v_school and is_current and id <> v_year;
  update public.academic_years set is_current = true where id = v_year;
end $$;

-- Register students for a semester (idempotent: never double-registers).
create or replace function public.register_students_for_semester(p_semester_id uuid, p_student_ids uuid[] default null)
returns integer language plpgsql security invoker set search_path = '' as $$
declare v_school uuid; v_count integer;
begin
  select school_id into v_school from public.semesters where id = p_semester_id;
  if v_school is null or not private.is_headmaster(v_school) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  insert into public.student_enrollments (school_id, student_id, semester_id, class_id)
  select s.school_id, s.id, p_semester_id, s.current_class_id
  from public.students s
  where s.school_id = v_school
    and s.enrollment_status = 'active'
    and s.current_class_id is not null
    and (p_student_ids is null or s.id = any (p_student_ids))
  on conflict (student_id, semester_id) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- ---------------------------------------------------------------------------
-- Students
-- ---------------------------------------------------------------------------
create or replace function public.transfer_student(p_student_id uuid, p_to_class_id uuid, p_reason text default null)
returns void language plpgsql security invoker set search_path = '' as $$
declare v_school uuid; v_from uuid;
begin
  select school_id, current_class_id into v_school, v_from from public.students where id = p_student_id;
  if v_school is null or not private.is_headmaster(v_school) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  if v_from is not distinct from p_to_class_id then
    raise exception 'Student is already in this class' using errcode = '23514';
  end if;
  if not exists (select 1 from public.classes where id = p_to_class_id and school_id = v_school and is_active) then
    raise exception 'Target class not found in this school' using errcode = '23514';
  end if;
  perform set_config('app.transfer_reason', coalesce(left(p_reason, 300), ''), true);
  update public.students set current_class_id = p_to_class_id where id = p_student_id;
end $$;

create or replace function public.set_student_status(p_student_id uuid, p_status text, p_reason text default null)
returns void language plpgsql security invoker set search_path = '' as $$
declare v_school uuid;
begin
  select school_id into v_school from public.students where id = p_student_id;
  if v_school is null or not private.is_headmaster(v_school) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  perform set_config('app.transfer_reason', coalesce(left(p_reason, 300), ''), true);
  update public.students set enrollment_status = p_status where id = p_student_id;
end $$;

create or replace function public.class_student_counts(p_school_id uuid)
returns table (class_id uuid, active integer, total integer)
language sql stable security invoker set search_path = '' as $$
  select s.current_class_id, count(*) filter (where s.enrollment_status = 'active')::int, count(*)::int
  from public.students s
  where s.school_id = p_school_id
  group by s.current_class_id;
$$;

-- ---------------------------------------------------------------------------
-- Attendance
-- ---------------------------------------------------------------------------
create or replace function public.save_attendance(
  p_class_id uuid, p_date date, p_records jsonb, p_submit boolean default false, p_notes text default null)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare v_school uuid; v_session uuid;
begin
  if not private.can_access_class(p_class_id) then
    raise exception 'You are not assigned to this class' using errcode = '42501';
  end if;
  if jsonb_typeof(p_records) <> 'array' then
    raise exception 'Records must be an array' using errcode = '22023';
  end if;
  select school_id into v_school from public.classes where id = p_class_id;

  insert into public.attendance_sessions (school_id, class_id, attendance_date, status, taken_by, submitted_at, notes)
  values (v_school, p_class_id, p_date, case when p_submit then 'submitted' else 'draft' end,
          (select auth.uid()), case when p_submit then now() end, nullif(btrim(p_notes), ''))
  on conflict (class_id, attendance_date) do update set
    status       = case when p_submit or public.attendance_sessions.status = 'submitted' then 'submitted' else 'draft' end,
    submitted_at = case when p_submit and public.attendance_sessions.status = 'draft' then now()
                        else public.attendance_sessions.submitted_at end,
    notes        = coalesce(excluded.notes, public.attendance_sessions.notes)
  returning id into v_session;

  insert into public.attendance_records (school_id, session_id, student_id, class_id, attendance_date, status, note)
  select v_school, v_session, (r ->> 'student_id')::uuid, p_class_id, p_date, r ->> 'status', nullif(btrim(r ->> 'note'), '')
  from jsonb_array_elements(p_records) r
  on conflict (student_id, class_id, attendance_date) do update
    set status = excluded.status, note = excluded.note
    where public.attendance_records.status is distinct from excluded.status
       or public.attendance_records.note is distinct from excluded.note;

  return v_session;
end $$;

-- Per-class status for one date (headmaster: whole school; teacher: own classes)
create or replace function public.attendance_overview(p_school_id uuid, p_date date)
returns table (
  class_id uuid, class_name text, level_order integer, students integer,
  session_id uuid, session_status text, submitted_at timestamptz, taken_by_name text,
  present integer, absent integer, late integer, excused integer, marked integer)
language sql stable security invoker set search_path = '' as $$
  select c.id, private.class_label(c.name, c.section), c.level_order,
         (select count(*) from public.students s where s.current_class_id = c.id and s.enrollment_status = 'active')::int,
         se.id, coalesce(se.status, 'not_started'), se.submitted_at, p.full_name,
         count(r.id) filter (where r.status = 'present')::int,
         count(r.id) filter (where r.status = 'absent')::int,
         count(r.id) filter (where r.status = 'late')::int,
         count(r.id) filter (where r.status = 'excused')::int,
         count(r.id)::int
  from public.classes c
  left join public.attendance_sessions se on se.class_id = c.id and se.attendance_date = p_date
  left join public.attendance_records r on r.session_id = se.id
  left join public.profiles p on p.id = se.taken_by
  where c.school_id = p_school_id and c.is_active
  group by c.id, se.id, p.full_name
  order by c.level_order, c.name, c.section;
$$;

-- Per-student attendance summary for a range with optional filters
create or replace function public.attendance_report(
  p_school_id uuid, p_from date, p_to date, p_class_id uuid default null, p_teacher_id uuid default null)
returns table (
  student_id uuid, admission_number text, student_name text, class_name text,
  days_marked integer, present integer, absent integer, late integer, excused integer, attendance_rate numeric)
language sql stable security invoker set search_path = '' as $$
  select s.id, s.admission_number, s.last_name || ', ' || s.first_name, private.class_label(c.name, c.section),
         count(r.id)::int,
         count(r.id) filter (where r.status = 'present')::int,
         count(r.id) filter (where r.status = 'absent')::int,
         count(r.id) filter (where r.status = 'late')::int,
         count(r.id) filter (where r.status = 'excused')::int,
         case when count(r.id) filter (where r.status <> 'excused') = 0 then null
              else round(100.0 * count(r.id) filter (where r.status in ('present','late'))
                         / count(r.id) filter (where r.status <> 'excused'), 1) end
  from public.attendance_records r
  join public.students s on s.id = r.student_id
  join public.classes c on c.id = r.class_id
  join public.attendance_sessions se on se.id = r.session_id
  where r.school_id = p_school_id
    and r.attendance_date between p_from and p_to
    and (p_class_id is null or r.class_id = p_class_id)
    and (p_teacher_id is null or se.taken_by = p_teacher_id)
  group by s.id, c.id
  order by c.level_order, c.name, 3;
$$;

create or replace function public.student_attendance_summary(p_student_id uuid, p_from date, p_to date)
returns jsonb language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'days_marked', count(*),
    'present', count(*) filter (where status = 'present'),
    'absent', count(*) filter (where status = 'absent'),
    'late', count(*) filter (where status = 'late'),
    'excused', count(*) filter (where status = 'excused'),
    'rate', case when count(*) filter (where status <> 'excused') = 0 then null
                 else round(100.0 * count(*) filter (where status in ('present','late'))
                            / count(*) filter (where status <> 'excused'), 1) end,
    'recent', coalesce((select jsonb_agg(x order by x.attendance_date desc) from (
        select attendance_date, status, note from public.attendance_records
        where student_id = p_student_id order by attendance_date desc limit 15) x), '[]'::jsonb)
  )
  from public.attendance_records
  where student_id = p_student_id and attendance_date between p_from and p_to;
$$;

-- ---------------------------------------------------------------------------
-- Grades
-- ---------------------------------------------------------------------------
create or replace function public.save_scores(p_assessment_id uuid, p_scores jsonb)
returns integer language plpgsql security invoker set search_path = '' as $$
declare v_school uuid; v_count integer := 0; r jsonb;
begin
  if not private.can_grade_assessment(p_assessment_id) then
    raise exception 'You are not assigned to this class and subject' using errcode = '42501';
  end if;
  if jsonb_typeof(p_scores) <> 'array' then
    raise exception 'Scores must be an array' using errcode = '22023';
  end if;
  select school_id into v_school from public.assessments where id = p_assessment_id;
  for r in select value from jsonb_array_elements(p_scores) loop
    if (r -> 'score') is null or jsonb_typeof(r -> 'score') = 'null' then
      delete from public.scores where assessment_id = p_assessment_id and student_id = (r ->> 'student_id')::uuid;
    else
      insert into public.scores (school_id, assessment_id, student_id, score, remark)
      values (v_school, p_assessment_id, (r ->> 'student_id')::uuid, (r ->> 'score')::numeric, nullif(btrim(r ->> 'remark'), ''))
      on conflict (assessment_id, student_id) do update
        set score = excluded.score, remark = excluded.remark
        where public.scores.score is distinct from excluded.score
           or public.scores.remark is distinct from excluded.remark;
    end if;
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Weighted totals: total = Σ(score / max_score × weight); percentage = total / Σweight × 100
create or replace function public.class_subject_results(p_semester_id uuid, p_class_id uuid, p_subject_id uuid)
returns table (
  student_id uuid, admission_number text, student_name text, total numeric, weight_total numeric,
  percentage numeric, grade text, remark text, scores_entered integer, assessments_count integer)
language sql stable security invoker set search_path = '' as $$
  with a as (
    select id, max_score, weight from public.assessments
    where semester_id = p_semester_id and class_id = p_class_id and subject_id = p_subject_id
  ),
  wt as (select coalesce(sum(weight), 0) as w, count(*) as n from a),
  st as (
    select s.id, s.admission_number, s.last_name || ', ' || s.first_name as name, s.school_id
    from public.students s
    where (s.current_class_id = p_class_id and s.enrollment_status = 'active')
       or exists (select 1 from public.student_enrollments e
                  where e.student_id = s.id and e.semester_id = p_semester_id
                    and e.class_id = p_class_id and e.status <> 'voided')
  ),
  agg as (
    select st.id, round(coalesce(sum(sc.score / a.max_score * a.weight), 0), 2) as total, count(sc.id) as cnt
    from st
    left join public.scores sc on sc.student_id = st.id and sc.assessment_id in (select id from a)
    left join a on a.id = sc.assessment_id
    group by st.id
  )
  select st.id, st.admission_number, st.name, agg.total, wt.w,
         case when wt.w > 0 then round(agg.total * 100 / wt.w, 2) end,
         b.grade, b.remark, agg.cnt::int, wt.n::int
  from st
  join agg on agg.id = st.id
  cross join wt
  left join lateral (
    select gb.grade, gb.remark
    from public.grading_scale_bands gb
    join public.grading_scales gs on gs.id = gb.scale_id
    where gs.school_id = st.school_id and gs.is_default and wt.w > 0
      and gb.min_score <= round(agg.total * 100 / wt.w, 2)
    order by gb.min_score desc limit 1
  ) b on true
  order by st.name;
$$;

-- All subject results for a single student in a semester
create or replace function public.student_semester_results(p_student_id uuid, p_semester_id uuid)
returns table (subject_id uuid, subject_name text, total numeric, weight_total numeric, percentage numeric,
               grade text, remark text, scores_entered integer, assessments_count integer)
language sql stable security invoker set search_path = '' as $$
  with subj as (
    select distinct a.subject_id, a.class_id from public.assessments a
    where a.semester_id = p_semester_id
      and a.class_id in (
        select class_id from public.student_enrollments where student_id = p_student_id and semester_id = p_semester_id
        union select current_class_id from public.students where id = p_student_id)
  )
  select subj.subject_id, sub.name, r.total, r.weight_total, r.percentage, r.grade, r.remark, r.scores_entered, r.assessments_count
  from subj
  join public.subjects sub on sub.id = subj.subject_id
  cross join lateral public.class_subject_results(p_semester_id, subj.class_id, subj.subject_id) r
  where r.student_id = p_student_id
  order by sub.name;
$$;

-- Grade-entry progress per class/subject assignment
create or replace function public.grade_entry_status(p_school_id uuid, p_semester_id uuid)
returns table (class_id uuid, class_name text, subject_id uuid, subject_name text, teacher_names text,
               assessments integer, weight_total numeric, students integer, scores_entered integer, scores_expected integer)
language sql stable security invoker set search_path = '' as $$
  with cs as (
    select ta.class_id, ta.subject_id, string_agg(distinct coalesce(nullif(p.full_name, ''), p.email), ', ') as teachers
    from public.teacher_assignments ta
    left join public.profiles p on p.id = ta.teacher_id
    where ta.school_id = p_school_id and ta.subject_id is not null
    group by ta.class_id, ta.subject_id
  )
  select c.id, private.class_label(c.name, c.section), s.id, s.name, cs.teachers,
         (select count(*) from public.assessments a where a.class_id = c.id and a.subject_id = s.id and a.semester_id = p_semester_id)::int,
         (select coalesce(sum(weight), 0) from public.assessments a where a.class_id = c.id and a.subject_id = s.id and a.semester_id = p_semester_id),
         (select count(*) from public.students st where st.current_class_id = c.id and st.enrollment_status = 'active')::int,
         (select count(*) from public.scores sc join public.assessments a on a.id = sc.assessment_id
           where a.class_id = c.id and a.subject_id = s.id and a.semester_id = p_semester_id)::int,
         ((select count(*) from public.assessments a where a.class_id = c.id and a.subject_id = s.id and a.semester_id = p_semester_id)
          * (select count(*) from public.students st where st.current_class_id = c.id and st.enrollment_status = 'active'))::int
  from cs
  join public.classes c on c.id = cs.class_id
  join public.subjects s on s.id = cs.subject_id
  order by c.level_order, c.name, s.name;
$$;

-- ---------------------------------------------------------------------------
-- Dashboards
-- ---------------------------------------------------------------------------
create or replace function public.headmaster_dashboard(p_school_id uuid, p_date date default current_date)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare v_sem record; v_result jsonb;
begin
  if not private.is_headmaster(p_school_id) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  select id, name, starts_on, ends_on into v_sem from public.semesters where school_id = p_school_id and is_current;

  select jsonb_build_object(
    'students_active', (select count(*) from public.students where school_id = p_school_id and enrollment_status = 'active'),
    'students_total',  (select count(*) from public.students where school_id = p_school_id),
    'students_unplaced', (select count(*) from public.students where school_id = p_school_id and enrollment_status = 'active' and current_class_id is null),
    'teachers',  (select count(*) from public.school_memberships where school_id = p_school_id and role = 'teacher' and status = 'active'),
    'classes',   (select count(*) from public.classes where school_id = p_school_id and is_active),
    'subjects',  (select count(*) from public.subjects where school_id = p_school_id and is_active),
    'current_semester', case when v_sem.id is null then null else jsonb_build_object(
        'id', v_sem.id, 'name', v_sem.name, 'starts_on', v_sem.starts_on, 'ends_on', v_sem.ends_on) end,
    'registered_this_semester', (select count(*) from public.student_enrollments
                                 where semester_id = v_sem.id and status <> 'voided'),
    'attendance_today', (
      select jsonb_build_object(
        'classes', count(*),
        'submitted', count(*) filter (where se.status = 'submitted'),
        'draft', count(*) filter (where se.status = 'draft'),
        'not_started', count(*) filter (where se.id is null))
      from public.classes c
      left join public.attendance_sessions se on se.class_id = c.id and se.attendance_date = p_date
      where c.school_id = p_school_id and c.is_active),
    'attendance_trend', (
      select coalesce(jsonb_agg(jsonb_build_object('date', d.day::date, 'marked', coalesce(t.marked, 0), 'rate', t.rate) order by d.day), '[]'::jsonb)
      from generate_series(p_date - 13, p_date, interval '1 day') d(day)
      left join lateral (
        select count(*) as marked,
               case when count(*) filter (where r.status <> 'excused') = 0 then null
                    else round(100.0 * count(*) filter (where r.status in ('present','late'))
                               / count(*) filter (where r.status <> 'excused'), 1) end as rate
        from public.attendance_records r
        where r.school_id = p_school_id and r.attendance_date = d.day::date
      ) t on true),
    'grade_entry', (
      select jsonb_build_object('assignments', count(*),
                                'with_assessments', count(*) filter (where g.assessments > 0),
                                'scores_entered', coalesce(sum(g.scores_entered), 0),
                                'scores_expected', coalesce(sum(g.scores_expected), 0))
      from public.grade_entry_status(p_school_id, v_sem.id) g)
  ) into v_result;
  return v_result;
end $$;

create or replace function public.teacher_dashboard(p_school_id uuid, p_date date default current_date)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare v_sem uuid;
begin
  if not private.is_member(p_school_id) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  select id into v_sem from public.semesters where school_id = p_school_id and is_current;
  return jsonb_build_object(
    'current_semester_id', v_sem,
    'current_semester', (select name from public.semesters where id = v_sem),
    'classes', coalesce((
      select jsonb_agg(x.obj order by x.level_order, x.class_name)
      from (
        select c.level_order, private.class_label(c.name, c.section) as class_name,
               jsonb_build_object(
                 'class_id', c.id, 'class_name', private.class_label(c.name, c.section),
                 'is_class_teacher', bool_or(ta.subject_id is null),
                 'subjects', coalesce(jsonb_agg(jsonb_build_object('subject_id', s.id, 'subject_name', s.name)
                                      order by s.name) filter (where s.id is not null), '[]'::jsonb),
                 'students', (select count(*) from public.students st
                              where st.current_class_id = c.id and st.enrollment_status = 'active'),
                 'attendance_status', coalesce((select se.status from public.attendance_sessions se
                                                where se.class_id = c.id and se.attendance_date = p_date), 'not_started')
               ) as obj
        from public.teacher_assignments ta
        join public.classes c on c.id = ta.class_id
        left join public.subjects s on s.id = ta.subject_id
        where ta.teacher_id = (select auth.uid()) and ta.school_id = p_school_id
        group by c.id
      ) x
    ), '[]'::jsonb),
    'grade_tasks', coalesce((
      select jsonb_agg(to_jsonb(g)) from public.grade_entry_status(p_school_id, v_sem) g
      where exists (select 1 from public.teacher_assignments ta
                    where ta.teacher_id = (select auth.uid()) and ta.class_id = g.class_id and ta.subject_id = g.subject_id)
    ), '[]'::jsonb)
  );
end $$;

-- Super admin: platform-wide aggregates (no student PII)
create or replace function public.platform_dashboard()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_super_admin() then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'schools_total', (select count(*) from public.schools),
    'schools_active', (select count(*) from public.schools where status = 'active'),
    'schools_inactive', (select count(*) from public.schools where status <> 'active'),
    'students_active', (select count(*) from public.students where enrollment_status = 'active'),
    'registered_current', (select count(*) from public.student_enrollments e
                           join public.semesters s on s.id = e.semester_id
                           where s.is_current and e.status <> 'voided'),
    'teachers', (select count(*) from public.school_memberships where role = 'teacher' and status = 'active'),
    'billing_current', (
      select jsonb_build_object(
        'records', count(*), 'due', coalesce(sum(b.amount_due), 0), 'paid', coalesce(sum(b.amount_paid), 0),
        'balance', coalesce(sum(b.balance), 0),
        'renewed', count(*) filter (where b.amount_due > 0 and b.balance <= 0),
        'pending', count(*) filter (where b.balance > 0 and (b.due_date is null or b.due_date >= current_date)),
        'overdue', count(*) filter (where b.balance > 0 and b.due_date < current_date))
      from public.semester_billing b join public.semesters s on s.id = b.semester_id where s.is_current),
    'schools_without_billing', (
      select count(*) from public.schools sc
      join public.semesters s on s.school_id = sc.id and s.is_current
      where sc.status = 'active' and not exists (select 1 from public.semester_billing b where b.semester_id = s.id)),
    'recent_activity', coalesce((
      select jsonb_agg(x) from (
        select a.id, a.created_at, a.action, a.entity_type, a.actor_role, sc.name as school_name,
               coalesce(nullif(p.full_name, ''), p.email) as actor_name
        from public.audit_logs a
        left join public.schools sc on sc.id = a.school_id
        left join public.profiles p on p.id = a.actor_id
        order by a.created_at desc limit 12) x), '[]'::jsonb)
  );
end $$;

create or replace function public.platform_school_summaries()
returns table (
  school_id uuid, name text, code text, status text, region text, created_at timestamptz,
  headmasters text, teachers integer, students_active integer,
  current_semester_id uuid, current_semester text, registered_current integer,
  billing_id uuid, amount_due numeric, amount_paid numeric, balance numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_super_admin() then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  return query
  select sc.id, sc.name, sc.code, sc.status, sc.region, sc.created_at,
         (select string_agg(coalesce(nullif(p.full_name, ''), p.email), ', ')
            from public.school_memberships m join public.profiles p on p.id = m.user_id
           where m.school_id = sc.id and m.role = 'headmaster' and m.status = 'active'),
         (select count(*) from public.school_memberships m where m.school_id = sc.id and m.role = 'teacher' and m.status = 'active')::int,
         (select count(*) from public.students st where st.school_id = sc.id and st.enrollment_status = 'active')::int,
         se.id, se.name,
         (select count(*) from public.student_enrollments e where e.semester_id = se.id and e.status <> 'voided')::int,
         b.id, b.amount_due, b.amount_paid, b.balance
  from public.schools sc
  left join public.semesters se on se.school_id = sc.id and se.is_current
  left join public.semester_billing b on b.semester_id = se.id
  order by sc.name;
end $$;

-- ---------------------------------------------------------------------------
-- Billing (super admin)
-- ---------------------------------------------------------------------------
-- Billable = DISTINCT students with a non-voided registration in the semester.
create or replace function public.billable_student_count(p_semester_id uuid)
returns integer language plpgsql stable security definer set search_path = '' as $$
declare v_school uuid;
begin
  select school_id into v_school from public.semesters where id = p_semester_id;
  if v_school is null then return 0; end if;
  if not (private.is_super_admin() or private.is_member_any_school_status(v_school, array['headmaster'])) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  return (select count(distinct student_id) from public.student_enrollments
          where semester_id = p_semester_id and status <> 'voided');
end $$;

create or replace function public.upsert_semester_billing(p_semester_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_school uuid; v_start date; v_count integer; v_settings record; v_id uuid;
begin
  if not private.is_super_admin() then
    raise exception 'Only the platform super admin can generate billing' using errcode = '42501';
  end if;
  select school_id, starts_on into v_school, v_start from public.semesters where id = p_semester_id;
  if v_school is null then
    raise exception 'Semester not found' using errcode = 'P0002';
  end if;
  v_count := public.billable_student_count(p_semester_id);
  select price_per_student, currency, billing_due_days into v_settings from public.platform_settings where id;

  insert into public.semester_billing (school_id, semester_id, student_count, price_per_student, currency, due_date, last_calculated_at)
  values (v_school, p_semester_id, v_count, v_settings.price_per_student, v_settings.currency,
          greatest(v_start, current_date) + v_settings.billing_due_days, now())
  on conflict (semester_id) do update
    set student_count = excluded.student_count, last_calculated_at = now()
  returning id into v_id;
  return v_id;
end $$;

-- Generate/refresh billing for every active school's current semester
create or replace function public.refresh_current_billing()
returns integer language plpgsql security definer set search_path = '' as $$
declare r record; n integer := 0;
begin
  if not private.is_super_admin() then
    raise exception 'Only the platform super admin can generate billing' using errcode = '42501';
  end if;
  for r in select s.id from public.semesters s join public.schools sc on sc.id = s.school_id
           where s.is_current and sc.status = 'active' loop
    perform public.upsert_semester_billing(r.id);
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.update_billing_terms(
  p_billing_id uuid, p_price_per_student numeric default null, p_due_date date default null, p_notes text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_super_admin() then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  if p_price_per_student is not null and p_price_per_student < 0 then
    raise exception 'Price cannot be negative' using errcode = '23514';
  end if;
  update public.semester_billing
     set price_per_student = coalesce(p_price_per_student, price_per_student),
         due_date = coalesce(p_due_date, due_date),
         notes = coalesce(nullif(btrim(p_notes), ''), notes)
   where id = p_billing_id;
  if not found then raise exception 'Billing record not found' using errcode = 'P0002'; end if;
end $$;

create or replace function public.record_payment(
  p_billing_id uuid, p_amount numeric, p_method text, p_reference text default null,
  p_paid_on date default current_date, p_notes text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_school uuid; v_id uuid;
begin
  if not private.is_super_admin() then
    raise exception 'Only an authorised platform administrator can record payments' using errcode = '42501';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Payment amount must be greater than zero' using errcode = '23514';
  end if;
  if p_paid_on > current_date then
    raise exception 'Payment date cannot be in the future' using errcode = '23514';
  end if;
  select school_id into v_school from public.semester_billing where id = p_billing_id;
  if v_school is null then raise exception 'Billing record not found' using errcode = 'P0002'; end if;
  insert into public.payments (school_id, billing_id, amount, method, reference, paid_on, notes, verification, recorded_by)
  values (v_school, p_billing_id, round(p_amount, 2), p_method, nullif(btrim(p_reference), ''), p_paid_on,
          nullif(btrim(p_notes), ''), 'recorded_by_admin', (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.void_payment(p_payment_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_super_admin() then
    raise exception 'Not authorised' using errcode = '42501';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'A reason is required to void a payment' using errcode = '23514';
  end if;
  update public.payments set status = 'voided', void_reason = left(btrim(p_reason), 300),
         voided_at = now(), voided_by = (select auth.uid())
   where id = p_payment_id and status = 'valid';
  if not found then raise exception 'Payment not found or already voided' using errcode = 'P0002'; end if;
end $$;

-- ---------------------------------------------------------------------------
-- Views (security_invoker => caller's RLS applies)
-- ---------------------------------------------------------------------------
create or replace view public.billing_overview with (security_invoker = true) as
select b.id, b.school_id, sc.name as school_name, sc.code as school_code, sc.status as school_status,
       b.semester_id, se.name as semester_name, ay.name as academic_year_name, se.is_current,
       b.student_count, b.price_per_student, b.currency, b.amount_due, b.amount_paid, b.balance,
       b.due_date, b.notes, b.last_calculated_at, b.created_at,
       case when b.amount_due = 0 then 'no_charge'
            when b.amount_paid <= 0 then 'unpaid'
            when b.amount_paid < b.amount_due then 'partial'
            when b.amount_paid = b.amount_due then 'paid'
            else 'overpaid' end as payment_status,
       case when b.amount_due = 0 then 'not_applicable'
            when b.balance <= 0 then 'renewed'
            when b.due_date is not null and b.due_date < current_date then 'overdue'
            else 'pending' end as renewal_status
from public.semester_billing b
join public.schools sc on sc.id = b.school_id
join public.semesters se on se.id = b.semester_id
join public.academic_years ay on ay.id = se.academic_year_id;

grant select on public.billing_overview to authenticated;
revoke all on public.billing_overview from anon;

-- ---------------------------------------------------------------------------
-- Function privileges: authenticated only (never anon)
-- ---------------------------------------------------------------------------
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated, service_role;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261025000005_security_hardening.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- School Management System — Migration 5: Security Hardening & Integrity Fixes
-- -----------------------------------------------------------------------------
-- Addresses:
--  * F-03: Profiles email lock (prevents unauthorized profile email manipulation)
--  * F-05: Server-side registration timestamp & actor enforcement
--  * F-07: Attendance session reopening restriction & attribution lock
--  * F-09: Attribution field immutability on students, assessments, and scores
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Profiles: prevent direct email and ID tampering (F-03)
-- -----------------------------------------------------------------------------
create or replace function private.validate_profile_update()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.id <> old.id then
    raise exception 'Profile ID cannot be changed' using errcode = '42501';
  end if;
  -- Only auth-sync trigger or super admin can change email on profiles
  if new.email is distinct from old.email and not (select private.is_super_admin()) then
    raise exception 'Email address cannot be changed directly on profile' using errcode = '42501';
  end if;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists validate_profile_update on public.profiles;
create trigger validate_profile_update
  before update on public.profiles
  for each row execute function private.validate_profile_update();

-- -----------------------------------------------------------------------------
-- 2. Enrollments: enforce server timestamp and auth.uid() on INSERT (F-05)
-- -----------------------------------------------------------------------------
create or replace function private.validate_enrollment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_deadline date; v_grace int; v_status text;
begin
  if tg_op = 'INSERT' then
    select registration_deadline, status into v_deadline, v_status from public.semesters where id = new.semester_id;
    if v_status = 'closed' then
      raise exception 'Registration is closed for this semester' using errcode = '23514';
    end if;
    -- Unless super admin is performing audited backfill, enforce now() and auth.uid()
    if not (select private.is_super_admin()) then
      new.registered_at := now();
      new.registered_by := (select auth.uid());
    else
      new.registered_at := coalesce(new.registered_at, now());
      new.registered_by := coalesce(new.registered_by, (select auth.uid()));
    end if;
    new.is_late := v_deadline is not null and (new.registered_at at time zone 'UTC')::date > v_deadline;
    if new.status <> 'registered' then
      raise exception 'New registrations must have status "registered"' using errcode = '23514';
    end if;
    return new;
  end if;

  if new.student_id <> old.student_id or new.semester_id <> old.semester_id or new.registered_at <> old.registered_at then
    raise exception 'Registration student, semester and date cannot be changed' using errcode = '42501';
  end if;
  if new.status is distinct from old.status then
    if new.status = 'voided' then
      select void_grace_days into v_grace from public.platform_settings where id;
      if now() > old.registered_at + make_interval(days => v_grace) and not (select private.is_super_admin()) then
        raise exception 'Registrations can only be voided within % days of registration', v_grace using errcode = '23514';
      end if;
      if coalesce(btrim(new.status_reason), '') = '' then
        raise exception 'A reason is required to void a registration' using errcode = '23514';
      end if;
    end if;
    new.status_changed_at := now();
  end if;
  return new;
end $$;

-- -----------------------------------------------------------------------------
-- 3. Attendance sessions: restrict draft reset to headmaster and lock attribution (F-07)
-- -----------------------------------------------------------------------------
create or replace function private.validate_attendance_session()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.attendance_date > current_date then
    raise exception 'Attendance cannot be recorded for a future date' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    new.taken_by := coalesce((select auth.uid()), new.taken_by);
  end if;
  if tg_op = 'UPDATE' then
    if (new.class_id <> old.class_id or new.attendance_date <> old.attendance_date) then
      raise exception 'Attendance class and date cannot be changed' using errcode = '42501';
    end if;
    -- Only headmaster can reopen a submitted session
    if old.status = 'submitted' and new.status = 'draft' and not private.is_headmaster(old.school_id) then
      raise exception 'Only the headmaster can reopen a submitted attendance register' using errcode = '42501';
    end if;
    new.taken_by := old.taken_by;
    if old.submitted_at is not null then
      new.submitted_at := old.submitted_at;
    end if;
  end if;
  if new.status = 'submitted' and new.submitted_at is null then
    new.submitted_at := now();
  end if;
  return new;
end $$;

-- -----------------------------------------------------------------------------
-- 4. Attribution locks for students, assessments, and scores (F-09)
-- -----------------------------------------------------------------------------
create or replace function private.validate_student()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.first_name := btrim(new.first_name);
  new.last_name := btrim(new.last_name);
  new.admission_number := upper(btrim(new.admission_number));
  if new.date_of_birth is not null and new.date_of_birth > current_date then
    raise exception 'Date of birth cannot be in the future' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    new.created_by := coalesce((select auth.uid()), new.created_by);
  end if;
  if tg_op = 'UPDATE' then
    new.created_by := old.created_by;
  end if;
  return new;
end $$;

create or replace function private.validate_assessment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_total numeric; v_max_existing numeric;
begin
  select coalesce(sum(weight), 0) into v_total
  from public.assessments
  where semester_id = new.semester_id and class_id = new.class_id and subject_id = new.subject_id
    and id <> new.id;
  if v_total + new.weight > 100 then
    raise exception 'Total assessment weight for this class and subject would be % (max 100)', v_total + new.weight
      using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' then
    if new.class_id <> old.class_id or new.subject_id <> old.subject_id or new.semester_id <> old.semester_id then
      raise exception 'Assessment class, subject and semester cannot be changed' using errcode = '42501';
    end if;
    select max(score) into v_max_existing from public.scores where assessment_id = new.id;
    if v_max_existing is not null and v_max_existing > new.max_score then
      raise exception 'Maximum mark cannot be lower than an existing score (%)', v_max_existing using errcode = '23514';
    end if;
    new.created_by := old.created_by;
  else
    new.created_by := coalesce((select auth.uid()), new.created_by);
  end if;
  return new;
end $$;

create or replace function private.validate_score()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_a record;
begin
  select max_score, class_id, semester_id into v_a from public.assessments where id = new.assessment_id;
  if new.score < 0 or new.score > v_a.max_score then
    raise exception 'Score must be between 0 and %', v_a.max_score using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and (new.assessment_id <> old.assessment_id or new.student_id <> old.student_id) then
    raise exception 'Score student and assessment cannot be changed' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.students s
    where s.id = new.student_id
      and (s.current_class_id = v_a.class_id
           or exists (select 1 from public.student_enrollments e
                      where e.student_id = s.id and e.semester_id = v_a.semester_id
                        and e.class_id = v_a.class_id and e.status <> 'voided'))
  ) then
    raise exception 'Student is not in the assessment''s class' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    new.entered_by := coalesce((select auth.uid()), new.entered_by);
  end if;
  if tg_op = 'UPDATE' then
    new.entered_by := old.entered_by;
  end if;
  return new;
end $$;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261026000006_major_features.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 6: Major Feature Enhancement
-- -----------------------------------------------------------------------------
-- Addresses:
--  1. Examinations & Assessment Linking
--  2. Subject Result Submissions & Review Workflow
--  3. Class Teacher Consolidated Results & Read-Only Access
--  4. Terminal Reports & Historical Result Snapshots
--  5. School-Configurable Grading Policy
--  6. Student Fees Management, Receipts & Reversals
--  7. Student Promotion & Academic Transition History
--  8. School Subscription Billing & Semester Renewal Workflow
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Examinations & Components
-- -----------------------------------------------------------------------------
create table if not exists public.examinations (
  id                uuid primary key default gen_random_uuid(),
  school_id         uuid not null references public.schools(id) on delete cascade,
  academic_year_id  uuid not null,
  semester_id       uuid not null,
  name              text not null check (char_length(btrim(name)) between 1 and 100),
  exam_type         text not null default 'end_of_term'
                    check (exam_type in ('mid_term','end_of_term','mock','class_test','continuous_assessment','other')),
  start_date        date,
  end_date          date,
  status            text not null default 'draft'
                    check (status in ('draft','open','submitted','reviewed','approved','published')),
  created_by        uuid references auth.users(id) on delete set null,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  check (end_date is null or start_date is null or end_date >= start_date),
  foreign key (academic_year_id, school_id) references public.academic_years(id, school_id) on delete restrict,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  unique (semester_id, name),
  unique (id, school_id)
);
create index if not exists examinations_semester_idx on public.examinations (semester_id, status);

create table if not exists public.examination_classes (
  examination_id uuid not null,
  class_id       uuid not null,
  school_id      uuid not null,
  created_at     timestamptz not null default now(),
  primary key (examination_id, class_id),
  foreign key (examination_id, school_id) references public.examinations(id, school_id) on delete cascade,
  foreign key (class_id, school_id) references public.classes(id, school_id) on delete cascade
);

create table if not exists public.examination_subjects (
  examination_id uuid not null,
  subject_id     uuid not null,
  school_id      uuid not null,
  created_at     timestamptz not null default now(),
  primary key (examination_id, subject_id),
  foreign key (examination_id, school_id) references public.examinations(id, school_id) on delete cascade,
  foreign key (subject_id, school_id) references public.subjects(id, school_id) on delete cascade
);

-- Link assessments to examinations (optional foreign key for backwards compatibility)
alter table public.assessments add column if not exists examination_id uuid;
do $$
begin
  if not exists (
    select 1 from information_schema.table_constraints
    where constraint_name = 'assessments_examination_fk' and table_name = 'assessments'
  ) then
    alter table public.assessments add constraint assessments_examination_fk
      foreign key (examination_id, school_id) references public.examinations(id, school_id) on delete cascade;
  end if;
end $$;
create index if not exists assessments_exam_idx on public.assessments (examination_id);

-- Enhance scores table to support absent, exempted, missing marks
alter table public.scores add column if not exists status text not null default 'present';
do $$
begin
  if not exists (
    select 1 from information_schema.check_constraints
    where constraint_name = 'scores_status_check'
  ) then
    alter table public.scores add constraint scores_status_check
      check (status in ('present','absent','exempted','missing'));
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 2. Subject Result Submissions & Review Workflow
-- -----------------------------------------------------------------------------
create table if not exists public.subject_result_submissions (
  id              uuid primary key default gen_random_uuid(),
  school_id       uuid not null references public.schools(id) on delete cascade,
  semester_id     uuid not null,
  class_id        uuid not null,
  subject_id      uuid not null,
  examination_id  uuid,
  status          text not null default 'draft'
                  check (status in ('draft','submitted','reviewed','approved','returned')),
  submitted_by    uuid references auth.users(id) on delete set null,
  submitted_at    timestamptz,
  reviewed_by     uuid references auth.users(id) on delete set null,
  reviewed_at     timestamptz,
  feedback        text check (feedback is null or char_length(feedback) <= 500),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  foreign key (class_id, school_id) references public.classes(id, school_id) on delete cascade,
  foreign key (subject_id, school_id) references public.subjects(id, school_id) on delete cascade,
  unique (semester_id, class_id, subject_id, examination_id)
);
create index if not exists subject_submissions_lookup_idx
  on public.subject_result_submissions (class_id, subject_id, semester_id);

-- -----------------------------------------------------------------------------
-- 3. School Grading Configurations
-- -----------------------------------------------------------------------------
create table if not exists public.school_grading_configs (
  school_id                     uuid primary key references public.schools(id) on delete cascade,
  pass_mark                     numeric(5,2) not null default 50.00 check (pass_mark between 0 and 100),
  show_position                 boolean not null default true,
  tie_ranking_policy            text not null default 'dense' check (tie_ranking_policy in ('dense','standard','none')),
  continuous_assessment_weight  numeric(5,2) not null default 30.00 check (continuous_assessment_weight between 0 and 100),
  exam_weight                   numeric(5,2) not null default 70.00 check (exam_weight between 0 and 100),
  conduct_options               text[] not null default array['Excellent','Very Good','Good','Fair','Needs Improvement'],
  attitude_options              text[] not null default array['Hardworking','Attentive','Cooperative','Inconsistent','Playful'],
  interest_options              text[] not null default array['Reading','Sports','Arts','Music','ICT','Science Club'],
  next_term_begins              date,
  headmaster_remarks_template   text,
  updated_at                    timestamptz not null default now()
);

-- -----------------------------------------------------------------------------
-- 4. Terminal Reports & Historical Result Snapshots
-- -----------------------------------------------------------------------------
create table if not exists public.terminal_reports (
  id                        uuid primary key default gen_random_uuid(),
  school_id                 uuid not null references public.schools(id) on delete cascade,
  student_id                uuid not null,
  academic_year_id          uuid not null,
  semester_id               uuid not null,
  class_id                  uuid not null,
  examination_id            uuid,
  status                    text not null default 'draft'
                            check (status in ('draft','reviewed','approved','published')),
  total_score               numeric(8,2) not null default 0,
  average_score             numeric(5,2) not null default 0,
  overall_grade             text,
  position                  integer,
  total_students            integer not null default 0,
  subjects_count            integer not null default 0,
  incomplete_subjects       integer not null default 0,
  attendance_present        integer not null default 0,
  attendance_absent         integer not null default 0,
  attendance_total          integer not null default 0,
  conduct                   text,
  attitude                  text,
  interest                  text,
  class_teacher_remarks     text check (class_teacher_remarks is null or char_length(class_teacher_remarks) <= 500),
  headmaster_remarks        text check (headmaster_remarks is null or char_length(headmaster_remarks) <= 500),
  promotion_recommendation  text check (promotion_recommendation is null or promotion_recommendation in ('promoted','promoted_on_probation','repeat','withdrawn','graduated')),
  next_class_id             uuid references public.classes(id) on delete set null,
  next_term_begins          date,
  snapshot_data             jsonb not null default '{}'::jsonb,
  needs_regeneration        boolean not null default false,
  published_at              timestamptz,
  published_by              uuid references auth.users(id) on delete set null,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  foreign key (student_id, school_id) references public.students(id, school_id) on delete cascade,
  foreign key (academic_year_id, school_id) references public.academic_years(id, school_id) on delete restrict,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  foreign key (class_id, school_id) references public.classes(id, school_id) on delete restrict,
  unique (student_id, semester_id, class_id)
);
create index if not exists terminal_reports_class_sem_idx
  on public.terminal_reports (class_id, semester_id, status);

-- -----------------------------------------------------------------------------
-- 5. Student Fee Management
-- -----------------------------------------------------------------------------
create table if not exists public.fee_categories (
  id          uuid primary key default gen_random_uuid(),
  school_id   uuid not null references public.schools(id) on delete cascade,
  name        text not null check (char_length(btrim(name)) between 1 and 80),
  description text check (description is null or char_length(description) <= 300),
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  unique (school_id, name)
);

create table if not exists public.fee_structures (
  id                uuid primary key default gen_random_uuid(),
  school_id         uuid not null references public.schools(id) on delete cascade,
  academic_year_id  uuid not null,
  semester_id       uuid not null,
  class_id          uuid,  -- null applies to all classes
  category_id       uuid not null references public.fee_categories(id) on delete restrict,
  name              text not null check (char_length(btrim(name)) between 1 and 100),
  amount            numeric(10,2) not null check (amount >= 0),
  due_date          date,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  foreign key (academic_year_id, school_id) references public.academic_years(id, school_id) on delete restrict,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  unique (id, school_id)
);
create index if not exists fee_structures_semester_idx on public.fee_structures (semester_id, class_id);

create table if not exists public.student_fee_charges (
  id                uuid primary key default gen_random_uuid(),
  school_id         uuid not null references public.schools(id) on delete cascade,
  student_id        uuid not null,
  semester_id       uuid not null,
  fee_structure_id  uuid references public.fee_structures(id) on delete set null,
  category_id       uuid references public.fee_categories(id) on delete restrict,
  description       text not null check (char_length(btrim(description)) between 1 and 200),
  amount            numeric(10,2) not null check (amount >= 0),
  discount_amount   numeric(10,2) not null default 0 check (discount_amount >= 0 and discount_amount <= amount),
  discount_reason   text check (discount_reason is null or char_length(discount_reason) <= 200),
  net_amount        numeric(10,2) generated always as (amount - discount_amount) stored,
  created_by        uuid references auth.users(id) on delete set null,
  created_at        timestamptz not null default now(),
  foreign key (student_id, school_id) references public.students(id, school_id) on delete cascade,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict
);
create index if not exists student_fee_charges_student_idx on public.student_fee_charges (student_id, semester_id);

create table if not exists public.student_fee_payments (
  id              uuid primary key default gen_random_uuid(),
  school_id       uuid not null references public.schools(id) on delete cascade,
  student_id      uuid not null,
  semester_id     uuid not null,
  receipt_number  text not null check (char_length(btrim(receipt_number)) between 3 and 40),
  amount          numeric(10,2) not null check (amount > 0),
  method          text not null check (method in ('cash','mobile_money','bank_transfer','cheque','card','other')),
  reference       text check (reference is null or char_length(reference) <= 100),
  paid_on         date not null default current_date,
  notes           text check (notes is null or char_length(notes) <= 500),
  status          text not null default 'valid' check (status in ('valid','reversed')),
  reversal_reason text check (reversal_reason is null or char_length(reversal_reason) <= 300),
  reversed_at     timestamptz,
  reversed_by     uuid references auth.users(id) on delete set null,
  recorded_by     uuid references auth.users(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  foreign key (student_id, school_id) references public.students(id, school_id) on delete cascade,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  unique (school_id, receipt_number)
);
create index if not exists student_fee_payments_student_idx on public.student_fee_payments (student_id, semester_id);

-- -----------------------------------------------------------------------------
-- 6. Student Promotion & Academic Transitions
-- -----------------------------------------------------------------------------
create table if not exists public.student_promotions (
  id                    uuid primary key default gen_random_uuid(),
  school_id             uuid not null references public.schools(id) on delete cascade,
  from_academic_year_id uuid not null,
  to_academic_year_id   uuid not null,
  from_class_id         uuid not null,
  to_class_id           uuid, -- null if graduating or withdrawing
  student_id            uuid not null,
  decision              text not null
                        check (decision in ('promoted','promoted_on_probation','repeated','graduated','withdrawn')),
  notes                 text check (notes is null or char_length(notes) <= 300),
  promoted_by           uuid references auth.users(id) on delete set null,
  promoted_at           timestamptz not null default now(),
  foreign key (from_academic_year_id, school_id) references public.academic_years(id, school_id) on delete restrict,
  foreign key (to_academic_year_id, school_id) references public.academic_years(id, school_id) on delete restrict,
  foreign key (from_class_id, school_id) references public.classes(id, school_id) on delete restrict,
  foreign key (student_id, school_id) references public.students(id, school_id) on delete cascade,
  unique (from_academic_year_id, student_id)
);
create index if not exists student_promotions_from_class_idx
  on public.student_promotions (from_academic_year_id, from_class_id);

-- -----------------------------------------------------------------------------
-- 7. School Subscription & Semester Renewals Enhancement
-- -----------------------------------------------------------------------------
alter table public.semester_billing add column if not exists invoice_number text;
alter table public.semester_billing add column if not exists subscription_status text not null default 'upcoming';
do $$
begin
  if not exists (
    select 1 from information_schema.check_constraints
    where constraint_name = 'semester_billing_status_check'
  ) then
    alter table public.semester_billing add constraint semester_billing_status_check
      check (subscription_status in ('upcoming','invoice_issued','awaiting_payment','paid','overdue','renewed','suspended'));
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 8. Authorization Helpers in schema 'private'
-- -----------------------------------------------------------------------------
-- Class teacher helper: Is user the assigned class (homeroom) teacher for this class?
create or replace function private.is_class_teacher(p_class_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.teacher_assignments ta
    join public.school_memberships m on m.school_id = ta.school_id and m.user_id = ta.teacher_id
    join public.schools s on s.id = ta.school_id
    where ta.class_id = p_class_id
      and ta.teacher_id = (select auth.uid())
      and ta.subject_id is null
      and m.status = 'active' and m.role = 'teacher'
      and s.status = 'active'
  );
$$;

create or replace function private.is_class_teacher_for_assessment(p_assessment_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select private.is_class_teacher(a.class_id)
    from public.assessments a where a.id = p_assessment_id
  ), false);
$$;

-- -----------------------------------------------------------------------------
-- 9. Row Level Security Policies
-- -----------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'examinations','examination_classes','examination_subjects',
    'subject_result_submissions','school_grading_configs','terminal_reports',
    'fee_categories','fee_structures','student_fee_charges','student_fee_payments','student_promotions'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

-- Examinations: Headmaster manages all, teachers read exams for their classes
create policy "examinations: headmaster all, teacher assigned" on public.examinations
  for select to authenticated using (
    private.is_headmaster(school_id)
    or (private.is_member(school_id) and exists (
      select 1 from public.examination_classes ec
      where ec.examination_id = examinations.id and private.teaches_class(ec.class_id)
    ))
    or (private.is_member(school_id) and not exists (
      select 1 from public.examination_classes ec where ec.examination_id = examinations.id
    ))
  );

create policy "examinations: headmaster insert" on public.examinations
  for insert to authenticated with check (private.is_headmaster(school_id));
create policy "examinations: headmaster update" on public.examinations
  for update to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));
create policy "examinations: headmaster delete" on public.examinations
  for delete to authenticated using (private.is_headmaster(school_id));

-- Examination classes & subjects
create policy "exam_classes: members read" on public.examination_classes
  for select to authenticated using (private.is_member(school_id));
create policy "exam_classes: headmaster write" on public.examination_classes
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

create policy "exam_subjects: members read" on public.examination_subjects
  for select to authenticated using (private.is_member(school_id));
create policy "exam_subjects: headmaster write" on public.examination_subjects
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- Update assessments read policy: Allow Class Teachers to view all assessments for their class!
drop policy if exists "assessments: headmaster or subject teacher read" on public.assessments;
create policy "assessments: headmaster, subject teacher or class teacher read" on public.assessments
  for select to authenticated using (
    (private.can_manage_subject_grades(class_id, subject_id) or private.is_class_teacher(class_id))
    and private.is_member(school_id)
  );

-- Update scores read policy: Allow Class Teachers to view all scores for their class!
drop policy if exists "scores: headmaster or subject teacher read" on public.scores;
create policy "scores: headmaster, subject teacher or class teacher read" on public.scores
  for select to authenticated using (
    (private.can_grade_assessment(assessment_id) or private.is_class_teacher_for_assessment(assessment_id))
    and private.is_member(school_id)
  );

-- Subject Result Submissions
create policy "submissions: headmaster, subject teacher or class teacher read" on public.subject_result_submissions
  for select to authenticated using (
    private.is_headmaster(school_id) or private.teaches_subject(class_id, subject_id) or private.is_class_teacher(class_id)
  );
create policy "submissions: headmaster or subject teacher insert" on public.subject_result_submissions
  for insert to authenticated with check (
    private.is_headmaster(school_id) or private.teaches_subject(class_id, subject_id)
  );
create policy "submissions: headmaster or subject teacher update" on public.subject_result_submissions
  for update to authenticated using (
    private.is_headmaster(school_id) or private.teaches_subject(class_id, subject_id)
  ) with check (
    private.is_headmaster(school_id) or private.teaches_subject(class_id, subject_id)
  );

-- School grading configurations
create policy "grading_configs: members read" on public.school_grading_configs
  for select to authenticated using (private.is_member(school_id));
create policy "grading_configs: headmaster write" on public.school_grading_configs
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- Terminal reports: Headmaster and Class Teacher read & manage
create policy "terminal_reports: headmaster or class teacher read" on public.terminal_reports
  for select to authenticated using (
    private.is_headmaster(school_id) or private.is_class_teacher(class_id)
  );
create policy "terminal_reports: headmaster or class teacher insert" on public.terminal_reports
  for insert to authenticated with check (
    private.is_headmaster(school_id) or private.is_class_teacher(class_id)
  );
create policy "terminal_reports: headmaster or class teacher update" on public.terminal_reports
  for update to authenticated using (
    private.is_headmaster(school_id) or private.is_class_teacher(class_id)
  ) with check (
    private.is_headmaster(school_id) or private.is_class_teacher(class_id)
  );

-- Fee management (Headmaster and Super Admin only; regular teachers cannot access)
create policy "fees: headmaster read categories" on public.fee_categories
  for select to authenticated using (private.is_headmaster(school_id) or (select private.is_super_admin()));
create policy "fees: headmaster write categories" on public.fee_categories
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

create policy "fees: headmaster read structures" on public.fee_structures
  for select to authenticated using (private.is_headmaster(school_id) or (select private.is_super_admin()));
create policy "fees: headmaster write structures" on public.fee_structures
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

create policy "fees: headmaster read charges" on public.student_fee_charges
  for select to authenticated using (private.is_headmaster(school_id) or (select private.is_super_admin()));
create policy "fees: headmaster write charges" on public.student_fee_charges
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

create policy "fees: headmaster read payments" on public.student_fee_payments
  for select to authenticated using (private.is_headmaster(school_id) or (select private.is_super_admin()));
create policy "fees: headmaster write payments" on public.student_fee_payments
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- Student promotions
create policy "promotions: headmaster or teacher read" on public.student_promotions
  for select to authenticated using (private.is_headmaster(school_id) or private.teaches_class(from_class_id));
create policy "promotions: headmaster write" on public.student_promotions
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- -----------------------------------------------------------------------------
-- 10. RPCs: Consolidated Results, Terminal Reports, Fees & Promotion
-- -----------------------------------------------------------------------------

-- Class teacher consolidated results across all subjects
create or replace function public.class_consolidated_results(
  p_semester_id uuid,
  p_class_id uuid,
  p_examination_id uuid default null
)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  v_school uuid;
  v_result jsonb;
begin
  select school_id into v_school from public.classes where id = p_class_id;
  if v_school is null then
    raise exception 'Class not found' using errcode = 'P0002';
  end if;

  if not (private.is_headmaster(v_school) or private.can_access_class(p_class_id)) then
    raise exception 'Not authorised to access class consolidated results' using errcode = '42501';
  end if;

  with class_subjects as (
    select distinct s.id as subject_id, s.name as subject_name, s.code as subject_code
    from public.teacher_assignments ta
    join public.subjects s on s.id = ta.subject_id
    where ta.class_id = p_class_id and s.is_active
    order by s.name
  ),
  class_students as (
    select st.id as student_id, st.admission_number, st.first_name, st.last_name,
           st.last_name || ', ' || st.first_name as student_name
    from public.students st
    where (st.current_class_id = p_class_id and st.enrollment_status = 'active')
       or exists (
         select 1 from public.student_enrollments e
         where e.student_id = st.id and e.semester_id = p_semester_id and e.class_id = p_class_id and e.status <> 'voided'
       )
    order by st.last_name, st.first_name
  ),
  subject_submissions as (
    select sub.subject_id, sub.status, sub.submitted_at, sub.feedback,
           p.full_name as teacher_name
    from public.subject_result_submissions sub
    left join public.profiles p on p.id = sub.submitted_by
    where sub.class_id = p_class_id and sub.semester_id = p_semester_id
      and (p_examination_id is null or sub.examination_id = p_examination_id)
  )
  select jsonb_build_object(
    'class_id', p_class_id,
    'semester_id', p_semester_id,
    'subjects', coalesce((select jsonb_agg(cs) from class_subjects cs), '[]'::jsonb),
    'submissions', coalesce((select jsonb_agg(ss) from subject_submissions ss), '[]'::jsonb),
    'students', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'student_id', stu.student_id,
          'admission_number', stu.admission_number,
          'student_name', stu.student_name,
          'subject_results', coalesce((
            select jsonb_agg(
              jsonb_build_object(
                'subject_id', cs.subject_id,
                'subject_name', cs.subject_name,
                'total', res.total,
                'percentage', res.percentage,
                'grade', res.grade,
                'remark', res.remark,
                'scores_entered', res.scores_entered,
                'assessments_count', res.assessments_count
              )
            )
            from class_subjects cs
            left join lateral public.class_subject_results(p_semester_id, p_class_id, cs.subject_id) res
              on res.student_id = stu.student_id
          ), '[]'::jsonb)
        )
      )
      from class_students stu
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end $$;

-- Batch promote students atomically
create or replace function public.promote_students(
  p_school_id uuid,
  p_from_year_id uuid,
  p_to_year_id uuid,
  p_from_class_id uuid,
  p_promotions jsonb
)
returns integer language plpgsql security invoker set search_path = '' as $$
declare
  v_count integer := 0;
  r jsonb;
  v_student_id uuid;
  v_to_class_id uuid;
  v_decision text;
  v_notes text;
begin
  if not private.is_headmaster(p_school_id) then
    raise exception 'Only headmasters can promote students' using errcode = '42501';
  end if;

  if jsonb_typeof(p_promotions) <> 'array' then
    raise exception 'Promotions payload must be an array' using errcode = '22023';
  end if;

  for r in select value from jsonb_array_elements(p_promotions) loop
    v_student_id := (r ->> 'student_id')::uuid;
    v_to_class_id := case when (r ->> 'to_class_id') is not null and (r ->> 'to_class_id') <> '' then (r ->> 'to_class_id')::uuid else null end;
    v_decision := r ->> 'decision';
    v_notes := r ->> 'notes';

    if v_to_class_id is not null and not exists (
      select 1 from public.classes where id = v_to_class_id and school_id = p_school_id and is_active
    ) then
      raise exception 'Destination class does not belong to this school' using errcode = '23514';
    end if;

    -- Record promotion
    insert into public.student_promotions (
      school_id, from_academic_year_id, to_academic_year_id, from_class_id, to_class_id,
      student_id, decision, notes, promoted_by
    ) values (
      p_school_id, p_from_year_id, p_to_year_id, p_from_class_id, v_to_class_id,
      v_student_id, v_decision, nullif(btrim(v_notes), ''), (select auth.uid())
    ) on conflict (from_academic_year_id, student_id) do update set
      to_academic_year_id = excluded.to_academic_year_id,
      from_class_id       = excluded.from_class_id,
      to_class_id         = excluded.to_class_id,
      decision            = excluded.decision,
      notes               = excluded.notes,
      promoted_by         = excluded.promoted_by,
      promoted_at         = now();

    -- Update student class/status safely
    if v_decision in ('promoted','promoted_on_probation') and v_to_class_id is not null then
      update public.students
      set current_class_id = v_to_class_id
      where id = v_student_id and school_id = p_school_id;
    elsif v_decision = 'graduated' then
      update public.students
      set enrollment_status = 'graduated'
      where id = v_student_id and school_id = p_school_id;
    elsif v_decision = 'withdrawn' then
      update public.students
      set enrollment_status = 'withdrawn'
      where id = v_student_id and school_id = p_school_id;
    end if;

    v_count := v_count + 1;
  end loop;

  return v_count;
end $$;

-- Student fee account statement RPC
create or replace function public.student_fee_statement(p_student_id uuid, p_semester_id uuid default null)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  v_school uuid;
  v_charges numeric(10,2) := 0;
  v_discounts numeric(10,2) := 0;
  v_paid numeric(10,2) := 0;
  v_balance numeric(10,2) := 0;
  v_res jsonb;
begin
  select school_id into v_school from public.students where id = p_student_id;
  if v_school is null or not (private.is_headmaster(v_school) or (select private.is_super_admin())) then
    raise exception 'Not authorised to view fee statements' using errcode = '42501';
  end if;

  select coalesce(sum(amount), 0), coalesce(sum(discount_amount), 0)
  into v_charges, v_discounts
  from public.student_fee_charges
  where student_id = p_student_id
    and (p_semester_id is null or semester_id = p_semester_id);

  select coalesce(sum(amount), 0)
  into v_paid
  from public.student_fee_payments
  where student_id = p_student_id and status = 'valid'
    and (p_semester_id is null or semester_id = p_semester_id);

  v_balance := (v_charges - v_discounts) - v_paid;

  select jsonb_build_object(
    'student_id', p_student_id,
    'total_charged', v_charges,
    'total_discounted', v_discounts,
    'net_charged', v_charges - v_discounts,
    'total_paid', v_paid,
    'balance', v_balance,
    'charges', coalesce((
      select jsonb_agg(c order by c.created_at)
      from public.student_fee_charges c
      where c.student_id = p_student_id
        and (p_semester_id is null or c.semester_id = p_semester_id)
    ), '[]'::jsonb),
    'payments', coalesce((
      select jsonb_agg(p order by p.paid_on desc, p.created_at desc)
      from public.student_fee_payments p
      where p.student_id = p_student_id
        and (p_semester_id is null or p.semester_id = p_semester_id)
    ), '[]'::jsonb)
  ) into v_res;

  return v_res;
end $$;

-- Triggers for updated_at on new tables
do $$
declare t text;
begin
  foreach t in array array[
    'examinations','subject_result_submissions','terminal_reports',
    'fee_structures','student_fee_payments'
  ] loop
    execute format('create trigger set_updated_at before update on public.%I
                    for each row execute function private.set_updated_at()', t);
  end loop;
end $$;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261028000007_school_logos.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 7: School Logos & Custom Branding
-- -----------------------------------------------------------------------------
-- 1. Adds logo_url column to public.schools
-- 2. Ensures public storage bucket school-logos exists
-- 3. Sets up storage policies for school logos
-- =============================================================================

-- 1. Add logo_url column to schools
alter table public.schools add column if not exists logo_url text check (logo_url is null or char_length(logo_url) <= 1000);

-- 2. Create school-logos storage bucket if it doesn't already exist
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'school-logos',
  'school-logos',
  true,
  5242880,
  array['image/png', 'image/jpeg', 'image/webp', 'image/svg+xml', 'image/gif']
)
on conflict (id) do update set
  public = true,
  file_size_limit = 5242880,
  allowed_mime_types = array['image/png', 'image/jpeg', 'image/webp', 'image/svg+xml', 'image/gif'];

-- 3. Storage access policies for school-logos
-- Anyone can view school logos (public bucket)
create policy "Public Access to School Logos"
on storage.objects for select
to public
using ( bucket_id = 'school-logos' );

-- Authenticated headmasters and platform admins can upload/manage logos
create policy "Authorized users can upload school logos"
on storage.objects for insert
to authenticated
with check ( bucket_id = 'school-logos' );

create policy "Authorized users can update school logos"
on storage.objects for update
to authenticated
using ( bucket_id = 'school-logos' );

create policy "Authorized users can delete school logos"
on storage.objects for delete
to authenticated
using ( bucket_id = 'school-logos' );



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261030000008_security_remediation_phase1.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 8: Security Remediation Phase 1 & Defense-in-Depth Hardening
-- -----------------------------------------------------------------------------
-- Addresses Priority Security Findings:
--  1. [F-01] Terminal Reports: Restrict publishing, remarks, and published edits
--  2. [F-02] Result Submissions: Restrict review/approval transitions to Headmaster
--  3. [F-03] Storage: Restrict school logo upload/update/delete to authorized headmaster
--  4. [F-04] Fee Payments: Revoke hard delete; lock payment attribution and immutability
--  5. [F-05] Multi-Tenancy: Add prevent_school_change triggers to Migration 6 tables
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. [F-01] Terminal Reports: Integrity Trigger & Lifecycle Enforcement
-- -----------------------------------------------------------------------------
create or replace function private.validate_terminal_report()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_is_hm boolean;
begin
  v_is_hm := private.is_headmaster(new.school_id) or (select private.is_super_admin());

  if tg_op = 'INSERT' then
    -- Non-headmaster cannot set status = 'published' on insert
    if new.status = 'published' and not v_is_hm then
      raise exception 'Only the headmaster can approve and publish a terminal report' using errcode = '42501';
    end if;

    -- Non-headmaster cannot forge headmaster remarks or promotion recommendation
    if not v_is_hm then
      new.headmaster_remarks := null;
      new.promotion_recommendation := null;
    end if;

    if new.status = 'published' then
      new.published_at := coalesce(new.published_at, now());
      new.published_by := coalesce((select auth.uid()), new.published_by);
    end if;

    return new;
  end if;

  if tg_op = 'UPDATE' then
    -- Once a report is published, non-headmasters cannot alter it at all
    if old.status = 'published' and not v_is_hm then
      raise exception 'Only the headmaster can modify or unpublish a published report card' using errcode = '42501';
    end if;

    -- Non-headmaster cannot transition report to 'published' or 'approved'
    if new.status in ('published','approved') and old.status not in ('published','approved') and not v_is_hm then
      raise exception 'Only the headmaster can approve and publish a terminal report' using errcode = '42501';
    end if;

    -- Non-headmaster cannot alter headmaster remarks or promotion recommendation
    if not v_is_hm then
      new.headmaster_remarks := old.headmaster_remarks;
      new.promotion_recommendation := old.promotion_recommendation;
    end if;

    -- Attribution locking on publishing
    if new.status = 'published' and (old.status is distinct from 'published' or old.published_by is null) then
      new.published_at := coalesce(new.published_at, now());
      new.published_by := coalesce((select auth.uid()), new.published_by);
    elsif new.status <> 'published' then
      new.published_at := null;
      new.published_by := null;
    else
      new.published_by := old.published_by;
      new.published_at := old.published_at;
    end if;

    new.updated_at := now();
    return new;
  end if;

  return new;
end $$;

drop trigger if exists validate_terminal_report on public.terminal_reports;
create trigger validate_terminal_report
  before insert or update on public.terminal_reports
  for each row execute function private.validate_terminal_report();

-- -----------------------------------------------------------------------------
-- 2. [F-02] Result Submissions: Restrict Review and Approval to Headmaster
-- -----------------------------------------------------------------------------
create or replace function private.validate_subject_result_submission()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_is_hm boolean;
begin
  v_is_hm := private.is_headmaster(new.school_id) or (select private.is_super_admin());

  if tg_op = 'INSERT' then
    if new.status in ('reviewed','approved') and not v_is_hm then
      raise exception 'Only the headmaster can review or approve subject submissions' using errcode = '42501';
    end if;

    new.submitted_by := coalesce((select auth.uid()), new.submitted_by);
    if new.status = 'submitted' and new.submitted_at is null then
      new.submitted_at := now();
    end if;

    if v_is_hm and new.status in ('reviewed','approved') then
      new.reviewed_by := coalesce((select auth.uid()), new.reviewed_by);
      new.reviewed_at := coalesce(new.reviewed_at, now());
    else
      new.reviewed_by := null;
      new.reviewed_at := null;
    end if;

    return new;
  end if;

  if tg_op = 'UPDATE' then
    -- Non-headmaster cannot transition status to 'reviewed', 'approved', or 'returned'
    if new.status in ('reviewed','approved','returned') and old.status not in ('reviewed','approved','returned') and not v_is_hm then
      raise exception 'Only the headmaster can review, approve, or return subject submissions' using errcode = '42501';
    end if;

    -- If already approved, teacher cannot revert or alter without headmaster
    if old.status = 'approved' and not v_is_hm then
      raise exception 'Only the headmaster can alter or reopen an approved subject submission' using errcode = '42501';
    end if;

    -- Attribution locks on submission
    if new.status = 'submitted' and old.status <> 'submitted' then
      new.submitted_by := coalesce((select auth.uid()), new.submitted_by);
      new.submitted_at := now();
    else
      new.submitted_by := old.submitted_by;
      new.submitted_at := old.submitted_at;
    end if;

    -- Attribution locks on review
    if v_is_hm and new.status in ('reviewed','approved','returned') then
      new.reviewed_by := coalesce((select auth.uid()), new.reviewed_by);
      new.reviewed_at := now();
    else
      new.reviewed_by := old.reviewed_by;
      new.reviewed_at := old.reviewed_at;
      new.feedback := old.feedback;
    end if;

    new.updated_at := now();
    return new;
  end if;

  return new;
end $$;

drop trigger if exists validate_subject_result_submission on public.subject_result_submissions;
create trigger validate_subject_result_submission
  before insert or update on public.subject_result_submissions
  for each row execute function private.validate_subject_result_submission();

-- -----------------------------------------------------------------------------
-- 3. [F-03] Storage: Multi-Tenant Authorization for `school-logos` Bucket
-- -----------------------------------------------------------------------------
create or replace function private.can_manage_school_logo(p_path text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  v_parts text[];
  v_school_id uuid;
begin
  if (select private.is_super_admin()) then
    return true;
  end if;

  v_parts := string_to_array(p_path, '/');
  if array_length(v_parts, 1) < 2 then
    return false;
  end if;

  -- Verify first segment of path is a valid UUID representing the school_id
  if v_parts[1] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;

  v_school_id := v_parts[1]::uuid;
  return private.is_headmaster(v_school_id);
end $$;
grant execute on function private.can_manage_school_logo(text) to authenticated, service_role;

-- Update Storage RLS policies to enforce school ownership on upload, update, delete
drop policy if exists "Authorized users can upload school logos" on storage.objects;
create policy "Authorized users can upload school logos"
on storage.objects for insert
to authenticated
with check (
  bucket_id = 'school-logos'
  and private.can_manage_school_logo(name)
);

drop policy if exists "Authorized users can update school logos" on storage.objects;
create policy "Authorized users can update school logos"
on storage.objects for update
to authenticated
using (
  bucket_id = 'school-logos'
  and private.can_manage_school_logo(name)
);

drop policy if exists "Authorized users can delete school logos" on storage.objects;
create policy "Authorized users can delete school logos"
on storage.objects for delete
to authenticated
using (
  bucket_id = 'school-logos'
  and private.can_manage_school_logo(name)
);

-- -----------------------------------------------------------------------------
-- 4. [F-04] Fee Management: Revoke Hard DELETE and Lock Payment Immutability
-- -----------------------------------------------------------------------------
-- Prevent hard deletion of payment records by any authenticated user
revoke delete on public.student_fee_payments from authenticated;

create or replace function private.validate_student_fee_payment()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.recorded_by := coalesce((select auth.uid()), new.recorded_by);
    new.status := 'valid';
    new.reversal_reason := null;
    new.reversed_at := null;
    new.reversed_by := null;
    return new;
  end if;

  if tg_op = 'UPDATE' then
    -- Financial transaction fields must be strictly immutable once recorded
    if new.school_id <> old.school_id or
       new.student_id <> old.student_id or
       new.semester_id <> old.semester_id or
       new.receipt_number <> old.receipt_number or
       new.amount <> old.amount or
       new.method <> old.method or
       new.paid_on <> old.paid_on or
       new.recorded_by <> old.recorded_by then
      raise exception 'Payment amount, receipt number, student, and date are immutable once recorded' using errcode = '42501';
    end if;

    -- Manage reversal workflow
    if old.status = 'valid' and new.status = 'reversed' then
      if coalesce(btrim(new.reversal_reason), '') = '' then
        raise exception 'A reason is required to reverse a fee payment' using errcode = '23514';
      end if;
      new.reversed_at := now();
      new.reversed_by := coalesce((select auth.uid()), new.reversed_by);
    elsif old.status = 'reversed' and new.status = 'valid' then
      raise exception 'A reversed fee payment cannot be un-reversed' using errcode = '42501';
    end if;

    new.updated_at := now();
    return new;
  end if;

  return new;
end $$;

drop trigger if exists validate_student_fee_payment on public.student_fee_payments;
create trigger validate_student_fee_payment
  before insert or update on public.student_fee_payments
  for each row execute function private.validate_student_fee_payment();

-- Fee charges attribution lock
create or replace function private.validate_student_fee_charge()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce((select auth.uid()), new.created_by);
    return new;
  end if;
  if tg_op = 'UPDATE' then
    new.created_by := old.created_by;
    return new;
  end if;
  return new;
end $$;

drop trigger if exists validate_student_fee_charge on public.student_fee_charges;
create trigger validate_student_fee_charge
  before insert or update on public.student_fee_charges
  for each row execute function private.validate_student_fee_charge();

-- -----------------------------------------------------------------------------
-- 5. [F-05] Multi-Tenancy: Attach prevent_school_change to Migration 6 Tables
-- -----------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'examinations','examination_classes','examination_subjects',
    'subject_result_submissions','school_grading_configs','terminal_reports',
    'fee_categories','fee_structures','student_fee_charges','student_fee_payments','student_promotions'
  ] loop
    execute format('drop trigger if exists prevent_school_change on public.%I', t);
    execute format('create trigger prevent_school_change before update of school_id on public.%I
                    for each row execute function private.prevent_school_change()', t);
  end loop;
end $$;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261101000009_communication_centre.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 9: Communication Centre (Bulk SMS & Manual WhatsApp Sharing)
-- -----------------------------------------------------------------------------
-- Addresses:
--  1. Communication settings & SMS gateway credentials (school-isolated)
--  2. Message templates for examinations, report cards, fees, attendance, announcements
--  3. Communication batches for bulk dispatches
--  4. SMS delivery logs, costs, and provider response tracking
--  5. WhatsApp manual report card share tracking & audit history
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Communication Settings
-- -----------------------------------------------------------------------------
create table if not exists public.communication_settings (
  id                  uuid primary key default gen_random_uuid(),
  school_id           uuid not null references public.schools(id) on delete cascade,
  sms_provider        text not null default 'arkesel' check (sms_provider in ('arkesel', 'hubtel', 'custom')),
  sender_id           text not null default 'SchoolMS' check (char_length(btrim(sender_id)) between 1 and 11),
  api_key             text check (api_key is null or char_length(api_key) <= 300),
  api_secret          text check (api_secret is null or char_length(api_secret) <= 300),
  school_signature    text check (school_signature is null or char_length(school_signature) <= 120),
  sms_rate_per_unit   numeric(6,4) not null default 0.0500 check (sms_rate_per_unit >= 0),
  is_sms_enabled      boolean not null default false,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  unique (school_id)
);
create index if not exists comm_settings_school_idx on public.communication_settings (school_id);

-- -----------------------------------------------------------------------------
-- 2. Message Templates
-- -----------------------------------------------------------------------------
create table if not exists public.message_templates (
  id          uuid primary key default gen_random_uuid(),
  school_id   uuid not null references public.schools(id) on delete cascade,
  title       text not null check (char_length(btrim(title)) between 1 and 100),
  category    text not null check (category in ('exam', 'report_card', 'fee', 'attendance', 'general')),
  content     text not null check (char_length(btrim(content)) between 1 and 1000),
  is_default  boolean not null default false,
  created_by  uuid references auth.users(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists message_templates_school_cat_idx on public.message_templates (school_id, category);

-- -----------------------------------------------------------------------------
-- 3. Communication Batches
-- -----------------------------------------------------------------------------
create table if not exists public.communication_batches (
  id                uuid primary key default gen_random_uuid(),
  school_id         uuid not null references public.schools(id) on delete cascade,
  channel           text not null check (channel in ('sms', 'whatsapp')),
  title             text not null check (char_length(btrim(title)) between 1 and 150),
  filter_type       text not null default 'all' check (filter_type in ('all', 'class', 'selected')),
  target_class_id   uuid references public.classes(id) on delete set null,
  total_recipients  integer not null default 0 check (total_recipients >= 0),
  successful_count  integer not null default 0 check (successful_count >= 0),
  failed_count      integer not null default 0 check (failed_count >= 0),
  estimated_cost    numeric(10,2) not null default 0.00 check (estimated_cost >= 0),
  status            text not null default 'completed' check (status in ('pending', 'processing', 'completed', 'failed', 'cancelled')),
  created_by        uuid references auth.users(id) on delete set null,
  created_at        timestamptz not null default now(),
  foreign key (target_class_id, school_id) references public.classes(id, school_id) on delete set null
);
create index if not exists comm_batches_school_idx on public.communication_batches (school_id, created_at desc);

-- -----------------------------------------------------------------------------
-- 4. SMS Delivery Logs
-- -----------------------------------------------------------------------------
create table if not exists public.sms_logs (
  id                  uuid primary key default gen_random_uuid(),
  school_id           uuid not null references public.schools(id) on delete cascade,
  batch_id            uuid references public.communication_batches(id) on delete set null,
  student_id          uuid references public.students(id) on delete set null,
  recipient_name      text not null check (char_length(btrim(recipient_name)) between 1 and 150),
  recipient_phone     text not null check (char_length(btrim(recipient_phone)) between 7 and 25),
  message             text not null check (char_length(message) <= 1500),
  units               integer not null default 1 check (units >= 1),
  estimated_cost      numeric(6,4) not null default 0.0500 check (estimated_cost >= 0),
  status              text not null default 'sent' check (status in ('pending', 'sent', 'delivered', 'failed')),
  provider            text not null default 'arkesel',
  provider_message_id text,
  error_message       text,
  sent_by             uuid references auth.users(id) on delete set null,
  created_at          timestamptz not null default now(),
  foreign key (student_id, school_id) references public.students(id, school_id) on delete set null
);
create index if not exists sms_logs_school_idx on public.sms_logs (school_id, created_at desc);
create index if not exists sms_logs_student_idx on public.sms_logs (student_id);

-- -----------------------------------------------------------------------------
-- 5. WhatsApp Manual Report Card Share Logs
-- -----------------------------------------------------------------------------
create table if not exists public.whatsapp_report_shares (
  id                  uuid primary key default gen_random_uuid(),
  school_id           uuid not null references public.schools(id) on delete cascade,
  student_id          uuid not null,
  terminal_report_id  uuid references public.terminal_reports(id) on delete set null,
  semester_id         uuid not null,
  class_id            uuid not null,
  parent_name         text not null check (char_length(btrim(parent_name)) between 1 and 150),
  parent_phone        text not null check (char_length(btrim(parent_phone)) between 7 and 25),
  message             text check (message is null or char_length(message) <= 1500),
  status              text not null default 'pdf_generated' check (status in ('pdf_generated', 'whatsapp_opened', 'marked_as_sent')),
  notes               text check (notes is null or char_length(notes) <= 500),
  shared_by           uuid references auth.users(id) on delete set null,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  foreign key (student_id, school_id) references public.students(id, school_id) on delete cascade,
  foreign key (semester_id, school_id) references public.semesters(id, school_id) on delete restrict,
  foreign key (class_id, school_id) references public.classes(id, school_id) on delete restrict,
  unique (student_id, semester_id, class_id)
);
create index if not exists whatsapp_shares_lookup_idx on public.whatsapp_report_shares (class_id, semester_id, status);

-- -----------------------------------------------------------------------------
-- 6. Row Level Security Policies
-- -----------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'communication_settings','message_templates','communication_batches','sms_logs','whatsapp_report_shares'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('grant select, insert, update on public.%I to authenticated', t);
  end loop;
end $$;

-- Hard delete revoked on audit log tables
revoke delete on public.sms_logs from authenticated;
revoke delete on public.whatsapp_report_shares from authenticated;

-- Communication settings: Headmasters and Super Admins manage
create policy "comm_settings: headmaster or super admin read" on public.communication_settings
  for select to authenticated using (private.is_headmaster(school_id) or (select private.is_super_admin()));

create policy "comm_settings: headmaster write" on public.communication_settings
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- Message templates: Members can read, Headmaster can manage
create policy "templates: members read" on public.message_templates
  for select to authenticated using (private.is_member(school_id));

create policy "templates: headmaster write" on public.message_templates
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- Communication batches: Members can read, Headmaster can manage
create policy "comm_batches: members read" on public.communication_batches
  for select to authenticated using (private.is_member(school_id));

create policy "comm_batches: headmaster write" on public.communication_batches
  for all to authenticated using (private.is_headmaster(school_id)) with check (private.is_headmaster(school_id));

-- SMS logs: Headmasters and Super Admins read; Headmaster inserts
create policy "sms_logs: headmaster or super admin read" on public.sms_logs
  for select to authenticated using (private.is_headmaster(school_id) or (select private.is_super_admin()));

create policy "sms_logs: headmaster insert" on public.sms_logs
  for insert to authenticated with check (private.is_headmaster(school_id));

-- WhatsApp report shares: Headmasters and assigned class teachers read and manage
create policy "whatsapp_shares: headmaster or class teacher read" on public.whatsapp_report_shares
  for select to authenticated using (private.is_headmaster(school_id) or private.teaches_class(class_id));

create policy "whatsapp_shares: headmaster or class teacher insert" on public.whatsapp_report_shares
  for insert to authenticated with check (private.is_headmaster(school_id) or private.teaches_class(class_id));

create policy "whatsapp_shares: headmaster or class teacher update" on public.whatsapp_report_shares
  for update to authenticated using (
    private.is_headmaster(school_id) or private.teaches_class(class_id)
  ) with check (
    private.is_headmaster(school_id) or private.teaches_class(class_id)
  );

-- -----------------------------------------------------------------------------
-- 7. Triggers for updated_at and prevent_school_change
-- -----------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['communication_settings','message_templates','whatsapp_report_shares'] loop
    execute format('create trigger set_updated_at before update on public.%I
                    for each row execute function private.set_updated_at()', t);
  end loop;

  foreach t in array array[
    'communication_settings','message_templates','communication_batches','sms_logs','whatsapp_report_shares'
  ] loop
    execute format('create trigger prevent_school_change before update of school_id on public.%I
                    for each row execute function private.prevent_school_change()', t);
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- 8. Seed Default Message Templates for Every School
-- -----------------------------------------------------------------------------
create or replace function public.seed_default_communication_templates(p_school_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not (private.is_headmaster(p_school_id) or (select private.is_super_admin())) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;

  insert into public.message_templates (school_id, title, category, content, is_default)
  values
    (p_school_id, 'Terminal Report Card Ready', 'report_card',
     'Dear {parent_name}, the examination report card for {student_name} ({class_name}) is ready for review. Please contact {school_name} for details. Thank you.', true),
    (p_school_id, 'Upcoming Examinations', 'exam',
     'Dear {parent_name}, please be informed that {exam_name} for {student_name} starts soon. Kindly ensure adequate revision at home. Regards, {school_name}.', true),
    (p_school_id, 'School Fee Reminder', 'fee',
     'Dear {parent_name}, this is a gentle reminder regarding school fees for {student_name}. Kindly settle outstanding balance at your earliest convenience. - {school_name}', true),
    (p_school_id, 'Attendance Notice', 'attendance',
     'Dear {parent_name}, please be notified that {student_name} was marked absent from {class_name} today. Please contact {school_name} if you have queries.', true),
    (p_school_id, 'General School Announcement', 'general',
     'Dear Parent/Guardian, please take note of important school announcements from {school_name}. Vacation begins on {date}. Best regards.', true)
  on conflict do nothing;

  -- Ensure settings exist with sensible defaults
  insert into public.communication_settings (school_id, sms_provider, sender_id, school_signature, is_sms_enabled)
  values (p_school_id, 'arkesel', 'SchoolMS', (select name from public.schools where id = p_school_id), false)
  on conflict (school_id) do nothing;
end $$;
grant execute on function public.seed_default_communication_templates(uuid) to authenticated, service_role;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261101000010_terms_and_privacy.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 10: Terms & Conditions and Privacy Policy Tracking
-- -----------------------------------------------------------------------------
-- Tracks when headmasters and schools agreed to Terms & Conditions and Privacy Policy
-- =============================================================================

alter table public.schools
  add column if not exists accepted_terms_at timestamptz,
  add column if not exists terms_version text default 'v1.0';

alter table public.school_memberships
  add column if not exists accepted_terms_at timestamptz,
  add column if not exists terms_version text default 'v1.0';

-- Reload PostgREST schema cache
notify pgrst, 'reload schema';



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261102000011_flexible_billing_and_paystack.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 11: Flexible School Billing and Paystack Payment Integration
-- -----------------------------------------------------------------------------
-- Enables:
-- 1. Per-school custom pricing, billing frequency (monthly or semester),
--    start dates, deadlines, grace periods, discounts, and fee markups.
-- 2. Automatic bill generation for monthly and semester frequencies.
-- 3. Paystack transaction tracking, reusable card authorizations, and
--    duplicate-safe billing reminder logs.
-- 4. Subscription status enforcement with complete data preservation.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. School Billing Configurations
-- -----------------------------------------------------------------------------
create table if not exists public.school_billing_configs (
  id                  uuid primary key default gen_random_uuid(),
  school_id           uuid not null unique references public.schools(id) on delete cascade,
  pricing_model       text not null default 'per_student' check (pricing_model in ('per_student', 'flat_rate')),
  price_per_student   numeric(10,2) not null default 5.00 check (price_per_student >= 0),
  flat_rate_amount    numeric(12,2) not null default 0.00 check (flat_rate_amount >= 0),
  billing_frequency   text not null default 'semester' check (billing_frequency in ('monthly', 'semester')),
  billing_start_date  date not null default current_date,
  next_billing_date   date,
  due_days            integer not null default 14 check (due_days >= 0),
  grace_period_days   integer not null default 7 check (grace_period_days >= 0),
  discount_type       text not null default 'none' check (discount_type in ('none', 'fixed', 'percentage')),
  discount_value      numeric(10,2) not null default 0.00 check (discount_value >= 0),
  pass_fee_markup     boolean not null default true,
  fee_markup_percent  numeric(5,2) not null default 3.00 check (fee_markup_percent >= 0),
  auto_charge_card    boolean not null default false,
  status              text not null default 'active' check (status in ('active', 'payment_pending', 'payment_overdue', 'grace_period', 'suspended', 'cancelled')),
  grace_period_end    date,
  notes               text check (notes is null or char_length(notes) <= 1000),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create index if not exists school_billing_configs_status_idx on public.school_billing_configs (status);
create index if not exists school_billing_configs_frequency_idx on public.school_billing_configs (billing_frequency);

-- Initial backfill for existing schools
insert into public.school_billing_configs (school_id, price_per_student, billing_frequency, billing_start_date, next_billing_date, due_days, grace_period_days)
select s.id,
       coalesce(ps.price_per_student, 5.00),
       'semester',
       current_date,
       current_date + interval '30 days',
       14,
       7
from public.schools s
cross join public.platform_settings ps
on conflict (school_id) do nothing;

-- Auto-provision billing config for newly registered schools
create or replace function private.provision_school_billing_config()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_default_price numeric(10,2) := 5.00;
  v_due_days integer := 14;
  v_grace_days integer := 7;
begin
  select price_per_student, billing_due_days, void_grace_days
    into v_default_price, v_due_days, v_grace_days
    from public.platform_settings
    limit 1;

  insert into public.school_billing_configs (
    school_id,
    price_per_student,
    billing_frequency,
    billing_start_date,
    next_billing_date,
    due_days,
    grace_period_days
  ) values (
    new.id,
    coalesce(v_default_price, 5.00),
    'semester',
    current_date,
    current_date + interval '30 days',
    coalesce(v_due_days, 14),
    coalesce(v_grace_days, 7)
  )
  on conflict (school_id) do nothing;

  return new;
end $$;

drop trigger if exists trg_provision_school_billing_config on public.schools;
create trigger trg_provision_school_billing_config
  after insert on public.schools
  for each row execute function private.provision_school_billing_config();

-- -----------------------------------------------------------------------------
-- 2. Extend Invoices (public.semester_billing)
-- -----------------------------------------------------------------------------
-- Make semester_id nullable to support monthly invoices without requiring a semester record
do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'semester_billing' and column_name = 'semester_id' and is_nullable = 'NO'
  ) then
    alter table public.semester_billing alter column semester_id drop not null;
  end if;
end $$;

-- Drop old strict unique constraint on semester_id if present
do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'semester_billing_semester_id_key' and conrelid = 'public.semester_billing'::regclass
  ) then
    alter table public.semester_billing drop constraint semester_billing_semester_id_key;
  end if;
end $$;

-- Add new columns for monthly billing, period labels, discounts, markups, and grace periods
alter table public.semester_billing
  add column if not exists billing_frequency text not null default 'semester' check (billing_frequency in ('monthly', 'semester')),
  add column if not exists billing_month date,
  add column if not exists period_label text,
  add column if not exists discount_amount numeric(12,2) not null default 0.00 check (discount_amount >= 0),
  add column if not exists fee_markup_amount numeric(12,2) not null default 0.00 check (fee_markup_amount >= 0),
  add column if not exists total_payable numeric(12,2),
  add column if not exists grace_period_end date;

-- Backfill total_payable for existing records
update public.semester_billing
set total_payable = amount_due
where total_payable is null;

-- Partial unique indexes to prevent duplicate invoices for the same school and billing period
create unique index if not exists semester_billing_school_sem_uq
  on public.semester_billing (school_id, semester_id)
  where semester_id is not null;

create unique index if not exists semester_billing_school_month_uq
  on public.semester_billing (school_id, billing_month)
  where billing_month is not null;

-- -----------------------------------------------------------------------------
-- 3. Paystack Recurring Card Authorizations
-- -----------------------------------------------------------------------------
create table if not exists public.payment_authorizations (
  id                 uuid primary key default gen_random_uuid(),
  school_id          uuid not null references public.schools(id) on delete cascade,
  authorization_code text not null,
  card_type          text,
  last4              text,
  exp_month          text,
  exp_year           text,
  bin                text,
  bank               text,
  channel            text not null default 'card',
  signature          text,
  reusable           boolean not null default true,
  country_code       text default 'GH',
  account_name       text,
  customer_email     text,
  is_default         boolean not null default true,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (school_id, authorization_code)
);

create index if not exists payment_authorizations_school_idx on public.payment_authorizations (school_id);

-- -----------------------------------------------------------------------------
-- 4. Paystack Transactions Log
-- -----------------------------------------------------------------------------
create table if not exists public.paystack_transactions (
  id                 uuid primary key default gen_random_uuid(),
  school_id          uuid references public.schools(id) on delete set null,
  billing_id         uuid references public.semester_billing(id) on delete set null,
  reference          text not null unique,
  event_type         text not null default 'checkout_init',
  amount             numeric(12,2) not null,
  currency           text not null default 'GHS',
  channel            text,
  status             text not null default 'pending', -- 'pending', 'success', 'failed'
  gateway_response   text,
  paid_at            timestamptz,
  customer_email     text,
  customer_code      text,
  authorization_code text,
  metadata           jsonb not null default '{}'::jsonb,
  raw_payload        jsonb,
  webhook_received_at timestamptz,
  created_at         timestamptz not null default now()
);

create index if not exists paystack_transactions_reference_idx on public.paystack_transactions (reference);
create index if not exists paystack_transactions_school_idx on public.paystack_transactions (school_id);
create index if not exists paystack_transactions_billing_idx on public.paystack_transactions (billing_id);

-- -----------------------------------------------------------------------------
-- 5. Billing Reminders (Guaranteed duplicate prevention)
-- -----------------------------------------------------------------------------
create table if not exists public.billing_reminders (
  id                 uuid primary key default gen_random_uuid(),
  school_id          uuid not null references public.schools(id) on delete cascade,
  billing_id         uuid references public.semester_billing(id) on delete set null,
  reminder_type      text not null check (reminder_type in ('due_soon', 'due_today', 'failed', 'grace_warning', 'auto_renewal_notice')),
  recipient_phone    text,
  recipient_email    text,
  channel            text not null check (channel in ('sms', 'email', 'in_app')),
  message            text not null check (char_length(message) <= 1000),
  status             text not null default 'sent' check (status in ('sent', 'failed')),
  sent_at            timestamptz not null default now(),
  unique (school_id, billing_id, reminder_type, channel)
);

create index if not exists billing_reminders_school_idx on public.billing_reminders (school_id);

-- -----------------------------------------------------------------------------
-- 6. Recreate public.billing_overview View
-- -----------------------------------------------------------------------------
drop view if exists public.billing_overview cascade;
create view public.billing_overview with (security_invoker = true) as
select b.id,
       b.school_id,
       sc.name as school_name,
       sc.code as school_code,
       sc.status as school_status,
       cfg.status as config_status,
       b.billing_frequency,
       b.billing_month,
       coalesce(
         b.period_label,
         case
           when b.semester_id is not null then se.name || ' · ' || ay.name
           when b.billing_month is not null then to_char(b.billing_month, 'FMMonth YYYY')
           else 'Invoice'
         end
       ) as period_label,
       b.semester_id,
       se.name as semester_name,
       ay.name as academic_year_name,
       coalesce(se.is_current, false) as is_current,
       b.student_count,
       b.price_per_student,
       b.currency,
       b.amount_due,
       b.discount_amount,
       b.fee_markup_amount,
       coalesce(b.total_payable, (b.amount_due - b.discount_amount + b.fee_markup_amount)) as total_payable,
       b.amount_paid,
       coalesce(
         b.total_payable - b.amount_paid,
         b.balance
       ) as balance,
       b.due_date,
       b.grace_period_end,
       b.invoice_number,
       b.notes,
       b.last_calculated_at,
       b.created_at,
       case
         when coalesce(b.total_payable, b.amount_due) = 0 then 'no_charge'
         when b.amount_paid <= 0 then 'unpaid'
         when b.amount_paid < coalesce(b.total_payable, b.amount_due) then 'partial'
         when b.amount_paid >= coalesce(b.total_payable, b.amount_due) then 'paid'
         else 'overpaid'
       end as payment_status,
       case
         when coalesce(b.total_payable, b.amount_due) = 0 then 'not_applicable'
         when b.amount_paid >= coalesce(b.total_payable, b.amount_due) then 'renewed'
         when b.grace_period_end is not null and b.grace_period_end < current_date and b.amount_paid < coalesce(b.total_payable, b.amount_due) then 'suspended'
         when b.due_date is not null and b.due_date < current_date and b.amount_paid < coalesce(b.total_payable, b.amount_due) then 'overdue'
         else 'pending'
       end as renewal_status
from public.semester_billing b
join public.schools sc on sc.id = b.school_id
left join public.school_billing_configs cfg on cfg.school_id = b.school_id
left join public.semesters se on se.id = b.semester_id
left join public.academic_years ay on ay.id = se.academic_year_id;

grant select on public.billing_overview to authenticated;
revoke all on public.billing_overview from anon;

-- -----------------------------------------------------------------------------
-- 7. RPC: Configure School Billing Arrangement (Super Admin only)
-- -----------------------------------------------------------------------------
create or replace function public.upsert_school_billing_config(
  p_school_id          uuid,
  p_price_per_student  numeric,
  p_billing_frequency  text,
  p_billing_start_date date,
  p_next_billing_date  date default null,
  p_due_days           integer default 14,
  p_grace_period_days  integer default 7,
  p_discount_type      text default 'none',
  p_discount_value     numeric default 0.00,
  p_pass_fee_markup    boolean default true,
  p_fee_markup_percent numeric default 3.00,
  p_auto_charge_card   boolean default false,
  p_status             text default 'active',
  p_notes              text default null
)
returns public.school_billing_configs
language plpgsql security definer set search_path = '' as $$
declare
  v_caller uuid := auth.uid();
  v_result public.school_billing_configs;
begin
  if not exists (select 1 from public.platform_admins where user_id = v_caller) then
    raise exception 'Unauthorized: Only platform super administrators can configure school billing' using errcode = '42501';
  end if;

  if not exists (select 1 from public.schools where id = p_school_id) then
    raise exception 'School not found' using errcode = 'P0002';
  end if;

  if p_price_per_student < 0 then
    raise exception 'Price per student cannot be negative' using errcode = '22003';
  end if;

  if p_billing_frequency not in ('monthly', 'semester') then
    raise exception 'Invalid billing frequency: must be monthly or semester' using errcode = '22023';
  end if;

  if p_discount_type not in ('none', 'fixed', 'percentage') then
    raise exception 'Invalid discount type' using errcode = '22023';
  end if;

  insert into public.school_billing_configs (
    school_id,
    price_per_student,
    billing_frequency,
    billing_start_date,
    next_billing_date,
    due_days,
    grace_period_days,
    discount_type,
    discount_value,
    pass_fee_markup,
    fee_markup_percent,
    auto_charge_card,
    status,
    notes,
    updated_at
  ) values (
    p_school_id,
    p_price_per_student,
    p_billing_frequency,
    coalesce(p_billing_start_date, current_date),
    p_next_billing_date,
    coalesce(p_due_days, 14),
    coalesce(p_grace_period_days, 7),
    coalesce(p_discount_type, 'none'),
    coalesce(p_discount_value, 0.00),
    coalesce(p_pass_fee_markup, true),
    coalesce(p_fee_markup_percent, 3.00),
    coalesce(p_auto_charge_card, false),
    coalesce(p_status, 'active'),
    p_notes,
    now()
  )
  on conflict (school_id) do update set
    price_per_student   = excluded.price_per_student,
    billing_frequency   = excluded.billing_frequency,
    billing_start_date  = excluded.billing_start_date,
    next_billing_date   = excluded.next_billing_date,
    due_days            = excluded.due_days,
    grace_period_days   = excluded.grace_period_days,
    discount_type       = excluded.discount_type,
    discount_value      = excluded.discount_value,
    pass_fee_markup     = excluded.pass_fee_markup,
    fee_markup_percent  = excluded.fee_markup_percent,
    auto_charge_card    = excluded.auto_charge_card,
    status              = excluded.status,
    notes               = excluded.notes,
    updated_at          = now()
  returning * into v_result;

  -- Audit configuration change
  insert into public.audit_logs (
    school_id, actor_id, actor_role, action, entity_type, entity_id, metadata
  ) values (
    p_school_id, v_caller, 'super_admin', 'configure_billing', 'school_billing_configs', v_result.id::text,
    jsonb_build_object(
      'price_per_student', p_price_per_student,
      'billing_frequency', p_billing_frequency,
      'discount_type', p_discount_type,
      'discount_value', p_discount_value,
      'pass_fee_markup', p_pass_fee_markup
    )
  );

  return v_result;
end $$;

-- -----------------------------------------------------------------------------
-- 8. RPC: Generate School Invoice (Monthly or Semester)
-- -----------------------------------------------------------------------------
create or replace function public.generate_school_invoice(
  p_school_id      uuid,
  p_period_date    date default current_date,
  p_semester_id    uuid default null
)
returns public.semester_billing
language plpgsql security definer set search_path = '' as $$
declare
  v_caller         uuid := auth.uid();
  v_cfg            public.school_billing_configs;
  v_student_count  integer := 0;
  v_price          numeric(10,2);
  v_subtotal       numeric(12,2);
  v_discount       numeric(12,2) := 0.00;
  v_markup         numeric(12,2) := 0.00;
  v_total          numeric(12,2);
  v_due_date       date;
  v_grace_end      date;
  v_period_label   text;
  v_billing_month  date;
  v_inv_number     text;
  v_result         public.semester_billing;
begin
  if not exists (select 1 from public.platform_admins where user_id = v_caller) then
    raise exception 'Unauthorized: Only platform super administrators can generate invoices' using errcode = '42501';
  end if;

  select * into v_cfg from public.school_billing_configs where school_id = p_school_id;
  if not found then
    -- Provision default if missing
    insert into public.school_billing_configs (school_id)
    values (p_school_id)
    returning * into v_cfg;
  end if;

  v_price := v_cfg.price_per_student;
  v_due_date := coalesce(p_period_date, current_date) + (v_cfg.due_days || ' days')::interval;
  v_grace_end := v_due_date + (v_cfg.grace_period_days || ' days')::interval;
  v_inv_number := 'INV-' || to_char(coalesce(p_period_date, current_date), 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));

  if v_cfg.billing_frequency = 'monthly' then
    v_billing_month := date_trunc('month', coalesce(p_period_date, current_date))::date;
    v_period_label := to_char(v_billing_month, 'FMMonth YYYY');

    -- Count active students currently enrolled in the school
    select count(distinct id) into v_student_count
    from public.students
    where school_id = p_school_id and enrollment_status = 'active';

    v_subtotal := v_student_count * v_price;

    -- Calculate discount
    if v_cfg.discount_type = 'percentage' and v_cfg.discount_value > 0 then
      v_discount := round(v_subtotal * (v_cfg.discount_value / 100.0), 2);
    elsif v_cfg.discount_type = 'fixed' and v_cfg.discount_value > 0 then
      v_discount := least(v_subtotal, v_cfg.discount_value);
    end if;

    -- Calculate 3% fee markup if enabled
    if v_cfg.pass_fee_markup and v_cfg.fee_markup_percent > 0 then
      v_markup := round((v_subtotal - v_discount) * (v_cfg.fee_markup_percent / 100.0), 2);
    end if;

    v_total := v_subtotal - v_discount + v_markup;

    insert into public.semester_billing (
      school_id,
      semester_id,
      billing_frequency,
      billing_month,
      period_label,
      student_count,
      price_per_student,
      currency,
      discount_amount,
      fee_markup_amount,
      total_payable,
      due_date,
      grace_period_end,
      invoice_number,
      subscription_status,
      last_calculated_at
    ) values (
      p_school_id,
      null,
      'monthly',
      v_billing_month,
      v_period_label,
      v_student_count,
      v_price,
      'GHS',
      v_discount,
      v_markup,
      v_total,
      v_due_date,
      v_grace_end,
      v_inv_number,
      'awaiting_payment',
      now()
    )
    on conflict (school_id, billing_month) where billing_month is not null
    do update set
      student_count      = excluded.student_count,
      price_per_student  = excluded.price_per_student,
      discount_amount    = excluded.discount_amount,
      fee_markup_amount  = excluded.fee_markup_amount,
      total_payable      = excluded.total_payable,
      due_date           = coalesce(public.semester_billing.due_date, excluded.due_date),
      grace_period_end   = coalesce(public.semester_billing.grace_period_end, excluded.grace_period_end),
      last_calculated_at = now()
    returning * into v_result;

  else
    -- Semester billing
    if p_semester_id is null then
      select id into p_semester_id
      from public.semesters
      where school_id = p_school_id and is_current = true
      limit 1;
    end if;

    if p_semester_id is null then
      raise exception 'No current semester found for school %', p_school_id using errcode = 'P0002';
    end if;

    -- Count registered students in this semester (excluding voided)
    select count(distinct student_id) into v_student_count
    from public.student_enrollments
    where semester_id = p_semester_id and status <> 'voided';

    select se.name || ' · ' || ay.name into v_period_label
    from public.semesters se
    join public.academic_years ay on ay.id = se.academic_year_id
    where se.id = p_semester_id;

    v_subtotal := v_student_count * v_price;

    if v_cfg.discount_type = 'percentage' and v_cfg.discount_value > 0 then
      v_discount := round(v_subtotal * (v_cfg.discount_value / 100.0), 2);
    elsif v_cfg.discount_type = 'fixed' and v_cfg.discount_value > 0 then
      v_discount := least(v_subtotal, v_cfg.discount_value);
    end if;

    if v_cfg.pass_fee_markup and v_cfg.fee_markup_percent > 0 then
      v_markup := round((v_subtotal - v_discount) * (v_cfg.fee_markup_percent / 100.0), 2);
    end if;

    v_total := v_subtotal - v_discount + v_markup;

    insert into public.semester_billing (
      school_id,
      semester_id,
      billing_frequency,
      period_label,
      student_count,
      price_per_student,
      currency,
      discount_amount,
      fee_markup_amount,
      total_payable,
      due_date,
      grace_period_end,
      invoice_number,
      subscription_status,
      last_calculated_at
    ) values (
      p_school_id,
      p_semester_id,
      'semester',
      v_period_label,
      v_student_count,
      v_price,
      'GHS',
      v_discount,
      v_markup,
      v_total,
      v_due_date,
      v_grace_end,
      v_inv_number,
      'awaiting_payment',
      now()
    )
    on conflict (school_id, semester_id) where semester_id is not null
    do update set
      student_count      = excluded.student_count,
      price_per_student  = excluded.price_per_student,
      discount_amount    = excluded.discount_amount,
      fee_markup_amount  = excluded.fee_markup_amount,
      total_payable      = excluded.total_payable,
      period_label       = coalesce(public.semester_billing.period_label, excluded.period_label),
      due_date           = coalesce(public.semester_billing.due_date, excluded.due_date),
      grace_period_end   = coalesce(public.semester_billing.grace_period_end, excluded.grace_period_end),
      last_calculated_at = now()
    returning * into v_result;

  end if;

  return v_result;
end $$;

-- -----------------------------------------------------------------------------
-- 9. RPC: Platform Billing Metrics
-- -----------------------------------------------------------------------------
create or replace function public.platform_billing_metrics()
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_caller uuid := auth.uid();
  v_total_schools integer := 0;
  v_active_schools integer := 0;
  v_monthly_schools integer := 0;
  v_semester_schools integer := 0;
  v_total_paid numeric(14,2) := 0;
  v_total_due numeric(14,2) := 0;
  v_outstanding numeric(14,2) := 0;
  v_overdue_schools integer := 0;
  v_grace_schools integer := 0;
  v_suspended_schools integer := 0;
begin
  if not exists (select 1 from public.platform_admins where user_id = v_caller) then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  select count(*) into v_total_schools from public.schools;
  select count(*) into v_active_schools from public.schools where status = 'active';

  select count(*) filter (where billing_frequency = 'monthly'),
         count(*) filter (where billing_frequency = 'semester'),
         count(*) filter (where status = 'grace_period'),
         count(*) filter (where status = 'suspended')
    into v_monthly_schools, v_semester_schools, v_grace_schools, v_suspended_schools
    from public.school_billing_configs;

  select coalesce(sum(amount), 0) into v_total_paid
  from public.payments
  where status = 'valid';

  select coalesce(sum(coalesce(total_payable, amount_due)), 0),
         coalesce(sum(greatest(0, coalesce(total_payable, amount_due) - amount_paid)), 0)
    into v_total_due, v_outstanding
    from public.semester_billing;

  select count(distinct school_id) into v_overdue_schools
  from public.semester_billing
  where due_date < current_date and amount_paid < coalesce(total_payable, amount_due);

  return jsonb_build_object(
    'total_schools', v_total_schools,
    'active_schools', v_active_schools,
    'monthly_schools', v_monthly_schools,
    'semester_schools', v_semester_schools,
    'total_paid', v_total_paid,
    'total_due', v_total_due,
    'outstanding', v_outstanding,
    'overdue_schools', v_overdue_schools,
    'grace_period_schools', v_grace_schools,
    'suspended_schools', v_suspended_schools
  );
end $$;

-- -----------------------------------------------------------------------------
-- 10. Row Level Security Policies
-- -----------------------------------------------------------------------------
alter table public.school_billing_configs enable row level security;
alter table public.payment_authorizations enable row level security;
alter table public.paystack_transactions enable row level security;
alter table public.billing_reminders enable row level security;

-- school_billing_configs: Super Admin full access, School Headmaster view own
drop policy if exists "billing_configs: super admin all" on public.school_billing_configs;
create policy "billing_configs: super admin all" on public.school_billing_configs
  for all to authenticated
  using (exists (select 1 from public.platform_admins where user_id = auth.uid()));

drop policy if exists "billing_configs: school view own" on public.school_billing_configs;
create policy "billing_configs: school view own" on public.school_billing_configs
  for select to authenticated
  using (exists (
    select 1 from public.school_memberships
    where school_id = public.school_billing_configs.school_id
      and user_id = auth.uid()
      and role = 'headmaster'
      and status = 'active'
  ));

-- payment_authorizations: Super Admin view all, Headmaster view own
drop policy if exists "authorizations: super admin all" on public.payment_authorizations;
create policy "authorizations: super admin all" on public.payment_authorizations
  for all to authenticated
  using (exists (select 1 from public.platform_admins where user_id = auth.uid()));

drop policy if exists "authorizations: school view own" on public.payment_authorizations;
create policy "authorizations: school view own" on public.payment_authorizations
  for select to authenticated
  using (exists (
    select 1 from public.school_memberships
    where school_id = public.payment_authorizations.school_id
      and user_id = auth.uid()
      and role = 'headmaster'
      and status = 'active'
  ));

-- paystack_transactions: Super Admin view all, Headmaster view own
drop policy if exists "paystack_tx: super admin all" on public.paystack_transactions;
create policy "paystack_tx: super admin all" on public.paystack_transactions
  for all to authenticated
  using (exists (select 1 from public.platform_admins where user_id = auth.uid()));

drop policy if exists "paystack_tx: school view own" on public.paystack_transactions;
create policy "paystack_tx: school view own" on public.paystack_transactions
  for select to authenticated
  using (exists (
    select 1 from public.school_memberships
    where school_id = public.paystack_transactions.school_id
      and user_id = auth.uid()
      and role = 'headmaster'
      and status = 'active'
  ));

-- billing_reminders: Super Admin view all, Headmaster view own
drop policy if exists "reminders: super admin all" on public.billing_reminders;
create policy "reminders: super admin all" on public.billing_reminders
  for all to authenticated
  using (exists (select 1 from public.platform_admins where user_id = auth.uid()));

drop policy if exists "reminders: school view own" on public.billing_reminders;
create policy "reminders: school view own" on public.billing_reminders
  for select to authenticated
  using (exists (
    select 1 from public.school_memberships
    where school_id = public.billing_reminders.school_id
      and user_id = auth.uid()
      and role = 'headmaster'
      and status = 'active'
  ));

-- Grant permissions to authenticated and service_role
grant select on public.school_billing_configs to authenticated;
grant select on public.payment_authorizations to authenticated;
grant select on public.paystack_transactions to authenticated;
grant select on public.billing_reminders to authenticated;

grant all on public.school_billing_configs to service_role;
grant all on public.payment_authorizations to service_role;
grant all on public.paystack_transactions to service_role;
grant all on public.billing_reminders to service_role;

grant execute on function public.upsert_school_billing_config to authenticated, service_role;
grant execute on function public.generate_school_invoice to authenticated, service_role;
grant execute on function public.platform_billing_metrics to authenticated, service_role;

-- Reload PostgREST schema cache
notify pgrst, 'reload schema';



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261105000012_remove_super_admin_fee_access.sql
-- -----------------------------------------------------------------------------

-- Migration: Revoke Super Admin access to school fees and payments
-- School fees management remains exclusively for authorized school administrators (headmasters)

-- 1. Redefine Fee Categories read policy (Headmaster only)
drop policy if exists "fees: headmaster read categories" on public.fee_categories;
create policy "fees: headmaster read categories" on public.fee_categories
  for select to authenticated using (private.is_headmaster(school_id));

-- 2. Redefine Fee Structures read policy (Headmaster only)
drop policy if exists "fees: headmaster read structures" on public.fee_structures;
create policy "fees: headmaster read structures" on public.fee_structures
  for select to authenticated using (private.is_headmaster(school_id));

-- 3. Redefine Student Fee Charges read policy (Headmaster only)
drop policy if exists "fees: headmaster read charges" on public.student_fee_charges;
create policy "fees: headmaster read charges" on public.student_fee_charges
  for select to authenticated using (private.is_headmaster(school_id));

-- 4. Redefine Student Fee Payments read policy (Headmaster only)
drop policy if exists "fees: headmaster read payments" on public.student_fee_payments;
create policy "fees: headmaster read payments" on public.student_fee_payments
  for select to authenticated using (private.is_headmaster(school_id));

-- 5. Update student_fee_statement RPC to disallow super admin
create or replace function public.student_fee_statement(p_student_id uuid, p_semester_id uuid default null)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  v_school uuid;
  v_charges numeric(10,2) := 0;
  v_discounts numeric(10,2) := 0;
  v_paid numeric(10,2) := 0;
  v_balance numeric(10,2) := 0;
  v_res jsonb;
begin
  select school_id into v_school from public.students where id = p_student_id;
  if v_school is null or not private.is_headmaster(v_school) then
    raise exception 'Not authorised to view fee statements' using errcode = '42501';
  end if;

  select coalesce(sum(amount), 0), coalesce(sum(discount_amount), 0)
  into v_charges, v_discounts
  from public.student_fee_charges
  where student_id = p_student_id
    and (p_semester_id is null or semester_id = p_semester_id);

  select coalesce(sum(amount), 0)
  into v_paid
  from public.student_fee_payments
  where student_id = p_student_id and status = 'valid'
    and (p_semester_id is null or semester_id = p_semester_id);

  v_balance := (v_charges - v_discounts) - v_paid;

  select jsonb_build_object(
    'student_id', p_student_id,
    'total_charged', v_charges,
    'total_discounted', v_discounts,
    'net_charged', v_charges - v_discounts,
    'total_paid', v_paid,
    'balance', v_balance,
    'charges', coalesce((
      select jsonb_agg(c order by c.created_at)
      from public.student_fee_charges c
      where c.student_id = p_student_id
        and (p_semester_id is null or c.semester_id = p_semester_id)
    ), '[]'::jsonb),
    'payments', coalesce((
      select jsonb_agg(p order by p.paid_on desc, p.created_at desc)
      from public.student_fee_payments p
      where p.student_id = p_student_id
        and (p_semester_id is null or p.semester_id = p_semester_id)
    ), '[]'::jsonb)
  ) into v_res;

  return v_res;
end $$;




-- -----------------------------------------------------------------------------
-- MIGRATION: 20261114000013_per_term_billing.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 13: Convert School Billing to Per-Term Billing Model
-- -----------------------------------------------------------------------------
-- Rules:
-- 1. Default pricing: GHS 3.00 per student per term.
-- 2. Term bill = number of active students × price per student.
-- 3. Remove monthly billing: all schools are billed per term only.
-- 4. Active student count snapshotted on invoice (e.g. week 2 / configured date).
-- 5. RPC to generate one invoice per term with fixed student snapshot count.
-- 6. Batch RPC to generate current-term invoices for all active schools.
-- 7. Convert any existing monthly configs to term billing. Old invoices/history preserved.
-- =============================================================================

-- 1. Update platform default settings to GHS 3.00
update public.platform_settings
set price_per_student = 3.00
where id = true;

-- Ensure default in platform_settings schema is 3.00
alter table public.platform_settings
  alter column price_per_student set default 3.00;

-- 2. Update default price in school_billing_configs table
alter table public.school_billing_configs
  alter column price_per_student set default 3.00,
  alter column billing_frequency set default 'term';

-- Drop the check constraint that only allowed 'monthly' and 'semester', allowing 'term' or 'semester'
alter table public.school_billing_configs
  drop constraint if exists school_billing_configs_billing_frequency_check;

alter table public.school_billing_configs
  add constraint school_billing_configs_billing_frequency_check
  check (billing_frequency in ('term', 'semester', 'monthly'));

-- 3. Migration: Convert all existing configs to term billing
update public.school_billing_configs
set billing_frequency = 'term',
    updated_at = now()
where billing_frequency in ('monthly', 'semester');

-- Also update any future default provisioning
create or replace function private.provision_school_billing_config()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_default_price numeric(10,2) := 3.00;
  v_due_days integer := 14;
begin
  select coalesce(price_per_student, 3.00)
    into v_default_price
    from public.platform_settings
   where id = true;

  insert into public.school_billing_configs (
    school_id,
    price_per_student,
    billing_frequency,
    billing_start_date,
    next_billing_date,
    due_days,
    grace_period_days,
    discount_type,
    discount_value,
    pass_fee_markup,
    fee_markup_percent,
    auto_charge_card,
    status
  ) values (
    new.id,
    v_default_price,
    'term',
    current_date,
    current_date + interval '90 days',
    v_due_days,
    7,
    'none',
    0.00,
    true,
    3.00,
    false,
    'active'
  )
  on conflict (school_id) do nothing;

  return new;
end $$;

-- 4. Update semester_billing table check constraint
alter table public.semester_billing
  drop constraint if exists semester_billing_billing_frequency_check;

alter table public.semester_billing
  add constraint semester_billing_billing_frequency_check
  check (billing_frequency in ('term', 'semester', 'monthly'));

-- Add snapshot_date column if not present
alter table public.semester_billing
  add column if not exists snapshot_date date;

-- 5. RPC: Count active students for a school on a snapshot date (week 2 of term or current date)
create or replace function public.school_active_student_snapshot(
  p_school_id     uuid,
  p_semester_id   uuid default null,
  p_snapshot_date date default null
)
returns integer
language plpgsql stable security definer set search_path = '' as $$
declare
  v_count integer := 0;
  v_sem_start date;
  v_effective_snapshot date := p_snapshot_date;
begin
  if p_semester_id is not null then
    select starts_on into v_sem_start
    from public.semesters
    where id = p_semester_id;
  end if;

  -- If no snapshot date is explicitly given, default to week 2 of the term (starts_on + 14 days) or current_date
  if v_effective_snapshot is null then
    if v_sem_start is not null then
      v_effective_snapshot := v_sem_start + interval '14 days';
    else
      v_effective_snapshot := current_date;
    end if;
  end if;

  -- Active students count: students belonging to the school who were admitted on or before snapshot date
  -- and whose status is active (or became inactive only after snapshot date).
  select count(distinct id) into v_count
  from public.students
  where school_id = p_school_id
    and enrollment_status = 'active'
    and (admission_date is null or admission_date <= v_effective_snapshot);

  -- Fallback if zero (e.g. all admission_dates unset or in future)
  if v_count = 0 then
    select count(distinct id) into v_count
    from public.students
    where school_id = p_school_id
      and enrollment_status = 'active';
  end if;

  return v_count;
end $$;

-- 6. RPC: Generate School Invoice for a Term
create or replace function public.generate_school_invoice(
  p_school_id      uuid,
  p_period_date    date default current_date,
  p_semester_id    uuid default null
)
returns public.semester_billing
language plpgsql security definer set search_path = '' as $$
declare
  v_caller         uuid := auth.uid();
  v_cfg            public.school_billing_configs;
  v_student_count  integer := 0;
  v_price          numeric(10,2);
  v_subtotal       numeric(12,2);
  v_discount       numeric(12,2) := 0.00;
  v_markup         numeric(12,2) := 0.00;
  v_total          numeric(12,2);
  v_due_date       date;
  v_grace_end      date;
  v_period_label   text;
  v_inv_number     text;
  v_snapshot_date  date;
  v_sem_start      date;
  v_result         public.semester_billing;
begin
  if not exists (select 1 from public.platform_admins where user_id = v_caller) then
    raise exception 'Unauthorized: Only platform super administrators can generate invoices' using errcode = '42501';
  end if;

  select * into v_cfg from public.school_billing_configs where school_id = p_school_id;
  if not found then
    insert into public.school_billing_configs (school_id, price_per_student, billing_frequency)
    values (p_school_id, 3.00, 'term')
    returning * into v_cfg;
  end if;

  v_price := coalesce(v_cfg.price_per_student, 3.00);

  -- Determine target semester/term
  if p_semester_id is null then
    select id, starts_on into p_semester_id, v_sem_start
    from public.semesters
    where school_id = p_school_id and is_current = true
    limit 1;
  else
    select starts_on into v_sem_start
    from public.semesters
    where id = p_semester_id;
  end if;

  if p_semester_id is null then
    raise exception 'No current term/semester found for school %', p_school_id using errcode = 'P0002';
  end if;

  -- Week 2 snapshot date (starts_on + 14 days)
  if v_sem_start is not null then
    v_snapshot_date := v_sem_start + interval '14 days';
  else
    v_snapshot_date := coalesce(p_period_date, current_date);
  end if;

  -- Snapshot student count: once stored, existing invoices preserve their count
  v_student_count := public.school_active_student_snapshot(p_school_id, p_semester_id, v_snapshot_date);

  select se.name || ' · ' || ay.name into v_period_label
  from public.semesters se
  join public.academic_years ay on ay.id = se.academic_year_id
  where se.id = p_semester_id;

  if v_period_label is null then
    select name into v_period_label from public.semesters where id = p_semester_id;
  end if;

  v_due_date := coalesce(v_sem_start, p_period_date, current_date) + (v_cfg.due_days || ' days')::interval;
  v_grace_end := v_due_date + (v_cfg.grace_period_days || ' days')::interval;
  v_inv_number := 'INV-' || to_char(coalesce(p_period_date, current_date), 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));

  v_subtotal := v_student_count * v_price;

  if v_cfg.discount_type = 'percentage' and v_cfg.discount_value > 0 then
    v_discount := round(v_subtotal * (v_cfg.discount_value / 100.0), 2);
  elsif v_cfg.discount_type = 'fixed' and v_cfg.discount_value > 0 then
    v_discount := least(v_subtotal, v_cfg.discount_value);
  end if;

  if v_cfg.pass_fee_markup and v_cfg.fee_markup_percent > 0 then
    v_markup := round((v_subtotal - v_discount) * (v_cfg.fee_markup_percent / 100.0), 2);
  end if;

  v_total := v_subtotal - v_discount + v_markup;

  insert into public.semester_billing (
    school_id,
    semester_id,
    billing_frequency,
    period_label,
    student_count,
    price_per_student,
    currency,
    discount_amount,
    fee_markup_amount,
    total_payable,
    due_date,
    grace_period_end,
    invoice_number,
    snapshot_date,
    subscription_status,
    last_calculated_at
  ) values (
    p_school_id,
    p_semester_id,
    'term',
    v_period_label,
    v_student_count,
    v_price,
    'GHS',
    v_discount,
    v_markup,
    v_total,
    v_due_date,
    v_grace_end,
    v_inv_number,
    v_snapshot_date,
    'awaiting_payment',
    now()
  )
  on conflict (school_id, semester_id) where semester_id is not null
  do update set
    -- If already generated, do NOT overwrite snapshot student_count or price_per_student unless recalculate requested
    period_label       = coalesce(public.semester_billing.period_label, excluded.period_label),
    due_date           = coalesce(public.semester_billing.due_date, excluded.due_date),
    grace_period_end   = coalesce(public.semester_billing.grace_period_end, excluded.grace_period_end),
    last_calculated_at = now()
  returning * into v_result;

  return v_result;
end $$;

-- 7. Batch RPC: Generate invoices for all active schools for current term
create or replace function public.generate_all_school_term_invoices()
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_caller         uuid := auth.uid();
  v_school         record;
  v_generated      integer := 0;
  v_skipped        integer := 0;
  v_errors         text[] := array[]::text[];
begin
  if not exists (select 1 from public.platform_admins where user_id = v_caller) then
    raise exception 'Unauthorized: Only platform super administrators can generate invoices' using errcode = '42501';
  end if;

  for v_school in
    select s.id, s.name, sem.id as current_sem_id
    from public.schools s
    left join public.semesters sem on sem.school_id = s.id and sem.is_current = true
    where s.status = 'active'
    order by s.name
  loop
    if v_school.current_sem_id is null then
      v_skipped := v_skipped + 1;
    else
      begin
        perform public.generate_school_invoice(v_school.id, current_date, v_school.current_sem_id);
        v_generated := v_generated + 1;
      exception when others then
        v_errors := array_append(v_errors, v_school.name || ': ' || sqlerrm);
      end;
    end if;
  end loop;

  return jsonb_build_object(
    'generated', v_generated,
    'skipped', v_skipped,
    'errors', v_errors
  );
end $$;

-- 8. RPC to update pricing configuration for a school
create or replace function public.upsert_school_billing_config(
  p_school_id          uuid,
  p_price_per_student  numeric,
  p_billing_frequency  text default 'term',
  p_billing_start_date date default current_date,
  p_next_billing_date  date default null,
  p_due_days           integer default 14,
  p_grace_period_days  integer default 7,
  p_discount_type      text default 'none',
  p_discount_value     numeric default 0.00,
  p_pass_fee_markup    boolean default true,
  p_fee_markup_percent numeric default 3.00,
  p_auto_charge_card   boolean default false,
  p_status             text default 'active',
  p_notes              text default null
)
returns public.school_billing_configs
language plpgsql security definer set search_path = '' as $$
declare
  v_caller uuid := auth.uid();
  v_result public.school_billing_configs;
begin
  if not exists (select 1 from public.platform_admins where user_id = v_caller) then
    raise exception 'Unauthorized: Only platform super administrators can configure school billing' using errcode = '42501';
  end if;

  if not exists (select 1 from public.schools where id = p_school_id) then
    raise exception 'School not found' using errcode = 'P0002';
  end if;

  if p_price_per_student < 0 then
    raise exception 'Price per student cannot be negative' using errcode = '22003';
  end if;

  insert into public.school_billing_configs (
    school_id,
    price_per_student,
    billing_frequency,
    billing_start_date,
    next_billing_date,
    due_days,
    grace_period_days,
    discount_type,
    discount_value,
    pass_fee_markup,
    fee_markup_percent,
    auto_charge_card,
    status,
    notes,
    updated_at
  ) values (
    p_school_id,
    p_price_per_student,
    'term',
    coalesce(p_billing_start_date, current_date),
    p_next_billing_date,
    coalesce(p_due_days, 14),
    coalesce(p_grace_period_days, 7),
    coalesce(p_discount_type, 'none'),
    coalesce(p_discount_value, 0.00),
    coalesce(p_pass_fee_markup, true),
    coalesce(p_fee_markup_percent, 3.00),
    coalesce(p_auto_charge_card, false),
    coalesce(p_status, 'active'),
    p_notes,
    now()
  )
  on conflict (school_id) do update set
    price_per_student   = excluded.price_per_student,
    billing_frequency   = 'term',
    billing_start_date  = excluded.billing_start_date,
    next_billing_date   = excluded.next_billing_date,
    due_days            = excluded.due_days,
    grace_period_days   = excluded.grace_period_days,
    discount_type       = excluded.discount_type,
    discount_value      = excluded.discount_value,
    pass_fee_markup     = excluded.pass_fee_markup,
    fee_markup_percent  = excluded.fee_markup_percent,
    auto_charge_card    = excluded.auto_charge_card,
    status              = excluded.status,
    notes               = excluded.notes,
    updated_at          = now()
  returning * into v_result;

  return v_result;
end $$;

-- 9. Recreate public.billing_overview View with snapshot_date & term support
drop view if exists public.billing_overview cascade;
create view public.billing_overview with (security_invoker = true) as
select b.id,
       b.school_id,
       sc.name as school_name,
       sc.code as school_code,
       sc.status as school_status,
       cfg.status as config_status,
       b.billing_frequency,
       b.billing_month,
       coalesce(
         b.period_label,
         case
           when b.semester_id is not null then se.name || ' · ' || ay.name
           when b.billing_month is not null then to_char(b.billing_month, 'FMMonth YYYY')
           else 'Term Invoice'
         end
       ) as period_label,
       b.semester_id,
       se.name as semester_name,
       ay.name as academic_year_name,
       coalesce(se.is_current, false) as is_current,
       b.student_count,
       b.price_per_student,
       b.currency,
       b.amount_due,
       b.discount_amount,
       b.fee_markup_amount,
       coalesce(b.total_payable, (b.amount_due - b.discount_amount + b.fee_markup_amount)) as total_payable,
       b.amount_paid,
       greatest(0, coalesce(b.total_payable, (b.amount_due - b.discount_amount + b.fee_markup_amount)) - b.amount_paid) as balance,
       b.due_date,
       b.grace_period_end,
       b.invoice_number,
       b.snapshot_date,
       b.notes,
       b.last_calculated_at,
       b.created_at,
       (select max(p.paid_on) from public.payments p where p.billing_id = b.id and p.status = 'valid') as last_paid_on,
       case
         when b.amount_due = 0 then 'no_charge'
         when b.amount_paid >= coalesce(b.total_payable, b.amount_due) then 'paid'
         when b.amount_paid > 0 then 'partial'
         else 'unpaid'
       end as payment_status,
       case
         when b.amount_due = 0 then 'not_applicable'
         when b.amount_paid >= coalesce(b.total_payable, b.amount_due) then 'renewed'
         when b.due_date < current_date and b.amount_paid < coalesce(b.total_payable, b.amount_due) then 'overdue'
         else 'pending'
       end as renewal_status
from public.semester_billing b
join public.schools sc on sc.id = b.school_id
left join public.semesters se on se.id = b.semester_id
left join public.academic_years ay on ay.id = se.academic_year_id
left join public.school_billing_configs cfg on cfg.school_id = b.school_id;

-- Grant execution
grant execute on function public.school_active_student_snapshot to authenticated, service_role;
grant execute on function public.generate_all_school_term_invoices to authenticated, service_role;
grant execute on function public.generate_school_invoice to authenticated, service_role;
grant execute on function public.upsert_school_billing_config to authenticated, service_role;




-- -----------------------------------------------------------------------------
-- MIGRATION: 20261114000014_term_billing_lifecycle.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 14: Comprehensive Per-Term Billing, Grace Period, Top-ups & Access Control
-- -----------------------------------------------------------------------------
-- Flow & Rules:
-- 1. Term Start: 30-day grace period with full access to register students. No invoice yet.
-- 2. Day 30: Snapshot active students & generate term invoice (count × price_per_student).
--    Due date is 7 days after issue. Invoices retain original price once issued.
-- 3. Access Rules:
--    - Grace period or invoice paid: full access.
--    - Invoice unpaid after due date: school is suspended. Headmaster & teachers only see billing page.
--    - Warning banner shown from issue date until paid.
--    - Access enforced on server in RLS and API.
-- 4. Top-ups:
--    - After snapshot, adding a student creates a top-up invoice (new students × price).
--    - Top-up invoices due in 7 days; school suspended if unpaid after due date.
-- 5. Payment:
--    - Paystack (card & mobile money): only webhook marks invoice paid, never redirect.
--    - Admin-only "Mark as paid" RPC with reference field for cash and bank transfers.
-- 6. Migration:
--    - Monthly-billed schools move to per-term flow from next term; historical data preserved.
-- =============================================================================

-- 1. Schema Enhancements on public.semester_billing
alter table public.semester_billing
  add column if not exists is_topup boolean not null default false,
  add column if not exists parent_billing_id uuid references public.semester_billing(id) on delete set null,
  add column if not exists issue_date date default current_date;

-- Drop old index that restricted to 1 invoice per semester across all types
drop index if exists public.semester_billing_school_sem_uq;

-- Recreate index to allow multiple top-up invoices while ensuring exactly 1 main term invoice per semester
create unique index if not exists semester_billing_school_sem_main_uq
  on public.semester_billing (school_id, semester_id)
  where semester_id is not null and (is_topup is false or is_topup is null);

-- 2. Schema Enhancements on public.school_billing_configs
alter table public.school_billing_configs
  add column if not exists pending_topup_count integer not null default 0 check (pending_topup_count >= 0),
  add column if not exists grace_period_end date,
  add column if not exists term_started_at date;

-- Ensure default pricing is GHS 3.00
alter table public.school_billing_configs
  alter column price_per_student set default 3.00;

-- 3. RLS policy on public.semester_billing and public.payments
-- Allow headmaster AND teachers to select billing records even when school is suspended
drop policy if exists "billing: super admin or own headmaster" on public.semester_billing;
create policy "billing: super admin or school staff" on public.semester_billing
  for select to authenticated using (
    (select private.is_super_admin()) or
    private.is_member_any_school_status(school_id, array['headmaster', 'teacher'])
  );

drop policy if exists "payments: super admin or own headmaster" on public.payments;
create policy "payments: super admin or school staff" on public.payments
  for select to authenticated using (
    (select private.is_super_admin()) or
    private.is_member_any_school_status(school_id, array['headmaster', 'teacher'])
  );

-- 4. Server-Side Enforcement Function: public.check_and_enforce_school_billing_status
create or replace function public.check_and_enforce_school_billing_status(p_school_id uuid)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_current_sem     record;
  v_cfg             record;
  v_main_invoice    record;
  v_price           numeric(10,2) := 3.00;
  v_student_count   integer := 0;
  v_subtotal        numeric(12,2);
  v_discount        numeric(12,2) := 0.00;
  v_markup          numeric(12,2) := 0.00;
  v_total           numeric(12,2);
  v_issue_date      date;
  v_due_date        date;
  v_grace_end       date;
  v_period_label    text;
  v_inv_number      text;
  v_days_into_term  integer := 0;
  v_is_overdue      boolean := false;
  v_has_unpaid      boolean := false;
  v_school_status   text;
  v_topup_pending   integer := 0;
begin
  select status into v_school_status from public.schools where id = p_school_id;
  if not found then
    return jsonb_build_object('error', 'School not found');
  end if;

  -- Load billing config
  select * into v_cfg from public.school_billing_configs where school_id = p_school_id;
  if found then
    v_price := coalesce(v_cfg.price_per_student, 3.00);
  else
    insert into public.school_billing_configs (school_id, price_per_student, billing_frequency, status)
    values (p_school_id, 3.00, 'term', 'active')
    returning * into v_cfg;
    v_price := 3.00;
  end if;

  -- Find current semester
  select s.id, s.starts_on, s.name, ay.name as academic_year_name
  into v_current_sem
  from public.semesters s
  left join public.academic_years ay on ay.id = s.academic_year_id
  where s.school_id = p_school_id and s.is_current = true
  limit 1;

  if v_current_sem.id is not null and v_current_sem.starts_on is not null then
    v_days_into_term := current_date - v_current_sem.starts_on;
    v_grace_end := v_current_sem.starts_on + interval '30 days';

    -- Update billing config with grace period end
    update public.school_billing_configs
    set grace_period_end = v_grace_end,
        term_started_at = v_current_sem.starts_on,
        updated_at = now()
    where school_id = p_school_id
      and (grace_period_end is distinct from v_grace_end or term_started_at is distinct from v_current_sem.starts_on);

    -- Check if main term invoice exists
    select * into v_main_invoice
    from public.semester_billing
    where school_id = p_school_id
      and semester_id = v_current_sem.id
      and (is_topup is false or is_topup is null)
    limit 1;

    -- Day 30 Invoice Generation:
    -- If 30 or more days into the term and no main invoice exists yet, snapshot and issue Day 30 invoice!
    if v_days_into_term >= 30 and v_main_invoice.id is null then
      v_issue_date := v_grace_end;
      v_due_date := v_issue_date + interval '7 days';

      -- Snapshot active students as of Day 30
      v_student_count := public.school_active_student_snapshot(p_school_id, v_current_sem.id, v_issue_date);
      if v_student_count = 0 then
        -- Count current active students if snapshot is 0
        select count(*) into v_student_count
        from public.students
        where school_id = p_school_id and enrollment_status = 'active';
      end if;

      v_period_label := v_current_sem.name || coalesce(' · ' || v_current_sem.academic_year_name, '');
      v_inv_number := 'INV-' || to_char(v_issue_date, 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));
      v_subtotal := v_student_count * v_price;

      if v_cfg.discount_type = 'percentage' and v_cfg.discount_value > 0 then
        v_discount := round(v_subtotal * (v_cfg.discount_value / 100.0), 2);
      elsif v_cfg.discount_type = 'fixed' and v_cfg.discount_value > 0 then
        v_discount := least(v_subtotal, v_cfg.discount_value);
      end if;

      if v_cfg.pass_fee_markup and v_cfg.fee_markup_percent > 0 then
        v_markup := round((v_subtotal - v_discount) * (v_cfg.fee_markup_percent / 100.0), 2);
      end if;

      v_total := v_subtotal - v_discount + v_markup;

      insert into public.semester_billing (
        school_id,
        semester_id,
        billing_frequency,
        period_label,
        student_count,
        price_per_student,
        currency,
        discount_amount,
        fee_markup_amount,
        total_payable,
        due_date,
        grace_period_end,
        invoice_number,
        snapshot_date,
        issue_date,
        is_topup,
        subscription_status,
        last_calculated_at
      ) values (
        p_school_id,
        v_current_sem.id,
        'term',
        v_period_label,
        v_student_count,
        v_price,
        'GHS',
        v_discount,
        v_markup,
        v_total,
        v_due_date,
        v_grace_end,
        v_inv_number,
        v_issue_date,
        v_issue_date,
        false,
        'awaiting_payment',
        now()
      )
      returning * into v_main_invoice;
    end if;
  end if;

  -- Calculate pending top-up students count
  select coalesce(sum(student_count), 0)
  into v_topup_pending
  from public.semester_billing
  where school_id = p_school_id
    and is_topup = true
    and amount_paid < coalesce(total_payable, amount_due);

  update public.school_billing_configs
  set pending_topup_count = v_topup_pending
  where school_id = p_school_id
    and pending_topup_count is distinct from v_topup_pending;

  -- Check if ANY invoice (main or top-up) is overdue and unpaid
  -- Due date has passed and balance > 0
  select exists (
    select 1
    from public.semester_billing
    where school_id = p_school_id
      and due_date < current_date
      and amount_paid < coalesce(total_payable, amount_due)
  ) into v_is_overdue;

  -- Check if has any unpaid invoices currently issued
  select exists (
    select 1
    from public.semester_billing
    where school_id = p_school_id
      and amount_paid < coalesce(total_payable, amount_due)
  ) into v_has_unpaid;

  -- Access Rule Enforcement:
  -- If overdue: suspend school immediately
  -- If paid or in grace period without overdue invoices: keep/restore school active
  if v_is_overdue then
    if v_school_status <> 'suspended' then
      update public.schools
      set status = 'suspended', updated_at = now()
      where id = p_school_id;
    end if;

    update public.school_billing_configs
    set status = 'payment_overdue', updated_at = now()
    where school_id = p_school_id and status <> 'payment_overdue';
  else
    -- Not overdue. If school was suspended due to billing, restore it to active!
    if v_school_status = 'suspended' then
      update public.schools
      set status = 'active', updated_at = now()
      where id = p_school_id;
    end if;

    if v_days_into_term < 30 and v_main_invoice.id is null then
      update public.school_billing_configs
      set status = 'active', updated_at = now()
      where school_id = p_school_id and status <> 'active';
    elsif v_has_unpaid then
      update public.school_billing_configs
      set status = 'awaiting_payment', updated_at = now()
      where school_id = p_school_id and status <> 'awaiting_payment';
    else
      update public.school_billing_configs
      set status = 'active', updated_at = now()
      where school_id = p_school_id and status <> 'active';
    end if;
  end if;

  return jsonb_build_object(
    'school_id', p_school_id,
    'school_status', case when v_is_overdue then 'suspended' else 'active' end,
    'in_grace_period', (v_days_into_term < 30),
    'grace_period_end', v_grace_end,
    'days_into_term', v_days_into_term,
    'days_remaining_in_grace', greatest(0, 30 - v_days_into_term),
    'is_overdue', v_is_overdue,
    'has_unpaid', v_has_unpaid,
    'pending_topup_count', v_topup_pending
  );
end $$;

-- 5. Batch Enforcement across all active schools
create or replace function public.check_and_enforce_all_schools_billing_status()
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_school record;
  v_count integer := 0;
begin
  if not private.is_super_admin() then
    raise exception 'Unauthorized: Only platform super administrators can batch enforce school billing' using errcode = '42501';
  end if;

  for v_school in select id from public.schools order by name loop
    perform public.check_and_enforce_school_billing_status(v_school.id);
    v_count := v_count + 1;
  end loop;

  return jsonb_build_object('checked_schools', v_count);
end $$;

-- 6. Trigger: Top-up Invoices on Student Addition
-- After snapshot, whenever a student is added, create a top-up invoice (due 7 days after created)
create or replace function private.handle_student_billing_topup()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_current_sem    record;
  v_main_invoice   record;
  v_cfg            record;
  v_price          numeric(10,2) := 3.00;
  v_inv_num        text;
  v_due_date       date;
  v_period_label   text;
begin
  -- Only trigger for active enrollments
  if new.enrollment_status <> 'active' then
    return new;
  end if;

  -- For updates, only trigger if transitioning from inactive/pending to active
  if tg_op = 'UPDATE' and old.enrollment_status = 'active' then
    return new;
  end if;

  -- Find current semester
  select s.id, s.name, ay.name as academic_year_name, s.starts_on
  into v_current_sem
  from public.semesters s
  left join public.academic_years ay on ay.id = s.academic_year_id
  where s.school_id = new.school_id and s.is_current = true
  limit 1;

  if v_current_sem.id is null then
    return new;
  end if;

  -- Check if main term invoice exists
  select * into v_main_invoice
  from public.semester_billing
  where school_id = new.school_id
    and semester_id = v_current_sem.id
    and (is_topup is false or is_topup is null)
  limit 1;

  -- If NO main invoice exists yet, we are still within the 30-day grace period!
  -- No top-up needed, student will be captured on Day 30 snapshot.
  if v_main_invoice.id is null then
    return new;
  end if;

  -- If student was admitted on or before snapshot date, do not duplicate charge
  if new.admission_date is not null and v_main_invoice.snapshot_date is not null and new.admission_date <= v_main_invoice.snapshot_date then
    return new;
  end if;

  -- Get agreed pricing
  select * into v_cfg from public.school_billing_configs where school_id = new.school_id;
  v_price := coalesce(v_main_invoice.price_per_student, v_cfg.price_per_student, 3.00);

  -- Top-up invoice due 7 days after creation
  v_due_date := current_date + interval '7 days';
  v_inv_num := 'TOP-' || to_char(current_date, 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));
  v_period_label := 'Top-up Invoice (+1 Student) · ' || v_current_sem.name || coalesce(' · ' || v_current_sem.academic_year_name, '');

  insert into public.semester_billing (
    school_id,
    semester_id,
    parent_billing_id,
    billing_frequency,
    period_label,
    student_count,
    price_per_student,
    currency,
    discount_amount,
    fee_markup_amount,
    total_payable,
    due_date,
    issue_date,
    invoice_number,
    is_topup,
    subscription_status,
    notes,
    last_calculated_at
  ) values (
    new.school_id,
    v_current_sem.id,
    v_main_invoice.id,
    'term',
    1,
    v_price,
    'GHS',
    0.00,
    0.00,
    v_price,
    v_due_date,
    current_date,
    v_inv_num,
    true,
    'awaiting_payment',
    'Post-snapshot student addition: ' || coalesce(new.first_name || ' ' || new.last_name, 'New Student'),
    now()
  );

  -- Update pending top-up count
  update public.school_billing_configs
  set pending_topup_count = pending_topup_count + 1,
      updated_at = now()
  where school_id = new.school_id;

  return new;
end $$;

drop trigger if exists trigger_student_billing_topup on public.students;
create trigger trigger_student_billing_topup
  after insert or update of enrollment_status on public.students
  for each row execute function private.handle_student_billing_topup();

-- 7. Admin-Only "Mark as Paid" RPC for Cash & Bank Transfers
create or replace function public.admin_mark_invoice_paid(
  p_billing_id uuid,
  p_amount     numeric default null,
  p_method     text default 'bank_transfer',
  p_reference  text default null,
  p_paid_on    date default current_date,
  p_notes      text default null
)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_caller     uuid := auth.uid();
  v_billing    record;
  v_amount     numeric(12,2);
  v_payment_id uuid;
begin
  if not private.is_super_admin() then
    raise exception 'Unauthorized: Only platform super administrators can record offline payments' using errcode = '42501';
  end if;

  select * into v_billing from public.semester_billing where id = p_billing_id;
  if not found then
    raise exception 'Invoice not found' using errcode = 'P0002';
  end if;

  if p_reference is null or btrim(p_reference) = '' then
    raise exception 'A valid reference number is required for cash and bank transfer payments' using errcode = '23514';
  end if;

  -- Default amount to remaining balance if not explicitly specified
  if p_amount is null or p_amount <= 0 then
    v_amount := greatest(0.01, coalesce(v_billing.total_payable, v_billing.amount_due) - v_billing.amount_paid);
  else
    v_amount := round(p_amount, 2);
  end if;

  if v_amount <= 0 then
    raise exception 'Payment amount must be greater than zero' using errcode = '23514';
  end if;

  insert into public.payments (
    school_id,
    billing_id,
    amount,
    method,
    reference,
    paid_on,
    notes,
    verification,
    provider,
    status,
    recorded_by
  ) values (
    v_billing.school_id,
    p_billing_id,
    v_amount,
    p_method,
    btrim(p_reference),
    coalesce(p_paid_on, current_date),
    coalesce(nullif(btrim(p_notes), ''), 'Offline payment recorded by Super Admin (' || p_method || ')'),
    'recorded_by_admin',
    'offline',
    'valid',
    v_caller
  )
  returning id into v_payment_id;

  -- Enforce status update immediately
  perform public.check_and_enforce_school_billing_status(v_billing.school_id);

  return v_payment_id;
end $$;

-- 8. Enhanced Payment Sync Trigger
-- Ensures subscription_status on invoice is updated and checks school status
create or replace function private.sync_amount_paid()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_billing_id uuid := coalesce(new.billing_id, old.billing_id);
  v_school_id  uuid := coalesce(new.school_id, old.school_id);
  v_total_paid numeric(12,2) := 0.00;
  v_payable    numeric(12,2) := 0.00;
begin
  if v_billing_id is not null then
    select coalesce(sum(amount), 0) into v_total_paid
    from public.payments
    where billing_id = v_billing_id and status = 'valid';

    select coalesce(total_payable, amount_due, 0) into v_payable
    from public.semester_billing
    where id = v_billing_id;

    update public.semester_billing
    set amount_paid = v_total_paid,
        subscription_status = case
          when v_total_paid >= v_payable and v_payable > 0 then 'paid'
          when v_total_paid > 0 then 'partial'
          else subscription_status
        end,
        updated_at = now()
    where id = v_billing_id;

    if v_school_id is null then
      select school_id into v_school_id from public.semester_billing where id = v_billing_id;
    end if;

    if v_school_id is not null then
      perform public.check_and_enforce_school_billing_status(v_school_id);
    end if;
  end if;

  return null;
end $$;

-- 9. Real-time Lazy Enforcement via public.my_context()
-- Every time a user's context is loaded on login or page load, runs lazy check!
create or replace function public.my_context()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_school_id uuid;
begin
  -- Lazy enforcement for caller's schools
  if v_uid is not null then
    for v_school_id in
      select m.school_id
      from public.school_memberships m
      where m.user_id = v_uid and m.status = 'active'
    loop
      perform public.check_and_enforce_school_billing_status(v_school_id);
    end loop;
  end if;

  return jsonb_build_object(
    'user_id', v_uid,
    'is_super_admin', private.is_super_admin(),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = v_uid),
    'memberships', coalesce((
      select jsonb_agg(jsonb_build_object(
        'membership_id', m.id, 'school_id', m.school_id, 'role', m.role, 'status', m.status,
        'school_name', s.name, 'school_code', s.code, 'school_status', s.status) order by s.name)
      from public.school_memberships m join public.schools s on s.id = m.school_id
      where m.user_id = v_uid and m.status = 'active'
    ), '[]'::jsonb)
  );
end $$;

-- 10. Recreate View public.billing_overview with Top-up & Grace Period columns
drop view if exists public.billing_overview cascade;
create view public.billing_overview with (security_invoker = true) as
select b.id,
       b.school_id,
       sc.name as school_name,
       sc.code as school_code,
       sc.status as school_status,
       cfg.status as config_status,
       b.billing_frequency,
       b.billing_month,
       coalesce(
         b.period_label,
         case
           when b.is_topup then 'Top-up Invoice (' || b.student_count || ' Students)'
           when b.semester_id is not null then se.name || coalesce(' · ' || ay.name, '')
           when b.billing_month is not null then to_char(b.billing_month, 'FMMonth YYYY')
           else 'Term Invoice'
         end
       ) as period_label,
       b.semester_id,
       se.name as semester_name,
       ay.name as academic_year_name,
       coalesce(se.is_current, false) as is_current,
       se.starts_on as term_starts_on,
       b.student_count,
       b.price_per_student,
       b.currency,
       b.amount_due,
       b.discount_amount,
       b.fee_markup_amount,
       coalesce(b.total_payable, (b.amount_due - b.discount_amount + b.fee_markup_amount)) as total_payable,
       b.amount_paid,
       greatest(0, coalesce(b.total_payable, (b.amount_due - b.discount_amount + b.fee_markup_amount)) - b.amount_paid) as balance,
       b.due_date,
       b.grace_period_end,
       b.invoice_number,
       b.snapshot_date,
       b.issue_date,
       b.is_topup,
       b.parent_billing_id,
       b.notes,
       b.last_calculated_at,
       b.created_at,
       (select max(p.paid_on) from public.payments p where p.billing_id = b.id and p.status = 'valid') as last_paid_on,
       case
         when b.amount_due = 0 and b.total_payable = 0 then 'no_charge'
         when b.amount_paid >= coalesce(b.total_payable, b.amount_due) then 'paid'
         when b.amount_paid > 0 then 'partial'
         else 'unpaid'
       end as payment_status,
       case
         when b.amount_due = 0 and b.total_payable = 0 then 'not_applicable'
         when b.amount_paid >= coalesce(b.total_payable, b.amount_due) then 'renewed'
         when b.due_date < current_date and b.amount_paid < coalesce(b.total_payable, b.amount_due) then 'overdue'
         else 'pending'
       end as renewal_status,
       case
         when se.starts_on is not null and current_date < (se.starts_on + interval '30 days') then true
         else false
       end as in_grace_period,
       case
         when se.starts_on is not null then greatest(0, 30 - (current_date - se.starts_on))
         else 0
       end as days_remaining_in_grace
from public.semester_billing b
join public.schools sc on sc.id = b.school_id
left join public.semesters se on se.id = b.semester_id
left join public.academic_years ay on ay.id = se.academic_year_id
left join public.school_billing_configs cfg on cfg.school_id = b.school_id;

-- Grants
grant execute on function public.check_and_enforce_school_billing_status to authenticated, service_role;
grant execute on function public.check_and_enforce_all_schools_billing_status to authenticated, service_role;
grant execute on function public.admin_mark_invoice_paid to authenticated, service_role;
grant execute on function public.my_context to authenticated, service_role;
grant select on public.billing_overview to authenticated;




-- -----------------------------------------------------------------------------
-- MIGRATION: 20261120000015_optimize_dashboard_queries.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 15: Optimize Dashboard Queries & Eliminate Statement Timeout
-- 
-- Root cause:
-- 1. grade_entry_status and headmaster_dashboard were defined as SECURITY INVOKER,
--    forcing Postgres to evaluate row-level security (RLS) policies 60,000+ times
--    for every correlated subquery on the students table.
-- 2. grade_entry_status used correlated scalar subqueries inside a SELECT over
--    all class-subject assignments (240 rows per school x 5 subqueries = 1,200 subqueries),
--    scanning tens of millions of rows and exceeding statement_timeout.
-- 3. Missing composite index on students (school_id, enrollment_status, current_class_id)
--    and student_enrollments (school_id, semester_id, status).
--
-- Fixes:
-- 1. Redefine grade_entry_status with single grouped CTEs and SECURITY DEFINER.
-- 2. Redefine headmaster_dashboard with conditional aggregation in 1 pass.
-- 3. Redefine teacher_dashboard with optimized student lookups.
-- 4. Redefine platform_dashboard with fast semi-join on current semester enrollments.
-- 5. Add school_dashboard_fees_summary RPC for instant fees aggregation.
-- 6. Add composite covering indexes.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Performance Indexes
-- -----------------------------------------------------------------------------

-- Index for counting/filtering students by school, status, and class
create index if not exists students_school_enrollment_class_idx
  on public.students (school_id, enrollment_status, current_class_id);

-- Index for filtering enrollments by school, semester, and status
create index if not exists student_enrollments_school_sem_status_idx
  on public.student_enrollments (school_id, semester_id, status);

-- Index for fast semester assessments lookup
create index if not exists assessments_school_sem_class_subj_idx
  on public.assessments (school_id, semester_id, class_id, subject_id);

-- Index for scores lookup by school and assessment
create index if not exists scores_school_assessment_idx
  on public.scores (school_id, assessment_id);

-- Partial index for active current semesters
create index if not exists semesters_is_current_idx
  on public.semesters (id) where is_current;


-- -----------------------------------------------------------------------------
-- 2. Optimized grade_entry_status (CTEs instead of correlated subqueries)
-- -----------------------------------------------------------------------------
create or replace function public.grade_entry_status(p_school_id uuid, p_semester_id uuid)
returns table (
  class_id uuid,
  class_name text,
  subject_id uuid,
  subject_name text,
  teacher_names text,
  assessments integer,
  weight_total numeric,
  students integer,
  scores_entered integer,
  scores_expected integer
)
language plpgsql stable security definer set search_path = '' as $$
begin
  -- Authorization check
  if not (private.is_headmaster(p_school_id) or private.is_member(p_school_id) or private.is_super_admin()) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;

  return query
  with
    -- 1. Count active students per class in this school (single grouped scan)
    class_students as (
      select st.current_class_id as cid, count(*)::int as active_students
      from public.students st
      where st.school_id = p_school_id
        and st.enrollment_status = 'active'
        and st.current_class_id is not null
      group by st.current_class_id
    ),
    -- 2. Aggregate assessments count & total weight for this school & semester
    assessment_stats as (
      select a.class_id as cid, a.subject_id as sid,
             count(*)::int as assessments_count,
             coalesce(sum(a.weight), 0)::numeric as weight_sum
      from public.assessments a
      where a.school_id = p_school_id and a.semester_id = p_semester_id
      group by a.class_id, a.subject_id
    ),
    -- 3. Aggregate scores entered
    score_stats as (
      select a.class_id as cid, a.subject_id as sid,
             count(sc.id)::int as scores_entered_count
      from public.assessments a
      join public.scores sc on sc.assessment_id = a.id and sc.school_id = p_school_id
      where a.school_id = p_school_id and a.semester_id = p_semester_id
      group by a.class_id, a.subject_id
    ),
    -- 4. Teacher names per class & subject
    cs as (
      select ta.class_id as cid, ta.subject_id as sid,
             string_agg(distinct coalesce(nullif(p.full_name, ''), p.email), ', ') as teachers
      from public.teacher_assignments ta
      left join public.profiles p on p.id = ta.teacher_id
      where ta.school_id = p_school_id and ta.subject_id is not null
      group by ta.class_id, ta.subject_id
    )
  select
    c.id as class_id,
    private.class_label(c.name, c.section) as class_name,
    s.id as subject_id,
    s.name as subject_name,
    cs.teachers,
    coalesce(ast.assessments_count, 0)::int as assessments,
    coalesce(ast.weight_sum, 0)::numeric as weight_total,
    coalesce(cst.active_students, 0)::int as students,
    coalesce(sst.scores_entered_count, 0)::int as scores_entered,
    (coalesce(ast.assessments_count, 0) * coalesce(cst.active_students, 0))::int as scores_expected
  from cs
  join public.classes c on c.id = cs.cid
  join public.subjects s on s.id = cs.sid
  left join class_students cst on cst.cid = c.id
  left join assessment_stats ast on ast.cid = c.id and ast.sid = s.id
  left join score_stats sst on sst.cid = c.id and sst.sid = s.id
  order by c.level_order, c.name, s.name;
end;
$$;

grant execute on function public.grade_entry_status(uuid, uuid) to authenticated, service_role;


-- -----------------------------------------------------------------------------
-- 3. Optimized headmaster_dashboard (Single pass aggregation + SECURITY DEFINER)
-- -----------------------------------------------------------------------------
create or replace function public.headmaster_dashboard(p_school_id uuid, p_date date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_sem record;
  v_result jsonb;
  v_students_active integer;
  v_students_total integer;
  v_students_unplaced integer;
  v_teachers integer;
  v_classes integer;
  v_subjects integer;
  v_registered_this_semester integer;
  v_attendance_today jsonb;
  v_attendance_trend jsonb;
  v_grade_entry jsonb;
begin
  if not (private.is_headmaster(p_school_id) or private.is_super_admin()) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;

  select id, name, starts_on, ends_on into v_sem
  from public.semesters
  where school_id = p_school_id and is_current
  limit 1;

  -- 1. Student counts in single pass using conditional aggregation
  select
    count(*) filter (where enrollment_status = 'active'),
    count(*),
    count(*) filter (where enrollment_status = 'active' and current_class_id is null)
  into v_students_active, v_students_total, v_students_unplaced
  from public.students
  where school_id = p_school_id;

  -- 2. Staff, classes, subjects
  select count(*) into v_teachers
  from public.school_memberships
  where school_id = p_school_id and role = 'teacher' and status = 'active';

  select count(*) into v_classes
  from public.classes
  where school_id = p_school_id and is_active;

  select count(*) into v_subjects
  from public.subjects
  where school_id = p_school_id and is_active;

  -- 3. Enrollments for current semester
  if v_sem.id is not null then
    select count(*) into v_registered_this_semester
    from public.student_enrollments
    where school_id = p_school_id and semester_id = v_sem.id and status <> 'voided';
  else
    v_registered_this_semester := 0;
  end if;

  -- 4. Attendance today
  select jsonb_build_object(
    'classes', count(*),
    'submitted', count(*) filter (where se.status = 'submitted'),
    'draft', count(*) filter (where se.status = 'draft'),
    'not_started', count(*) filter (where se.id is null))
  into v_attendance_today
  from public.classes c
  left join public.attendance_sessions se on se.class_id = c.id and se.attendance_date = p_date and se.school_id = p_school_id
  where c.school_id = p_school_id and c.is_active;

  -- 5. Attendance trend (last 14 days) in single grouped query
  with date_range as (
    select generate_series(p_date - 13, p_date, interval '1 day')::date as day
  ),
  att_summary as (
    select
      r.attendance_date as day,
      count(*) as marked,
      case when count(*) filter (where r.status <> 'excused') = 0 then null
           else round(100.0 * count(*) filter (where r.status in ('present','late'))
                      / count(*) filter (where r.status <> 'excused'), 1) end as rate
    from public.attendance_records r
    where r.school_id = p_school_id
      and r.attendance_date between (p_date - 13) and p_date
    group by r.attendance_date
  )
  select coalesce(jsonb_agg(
    jsonb_build_object('date', dr.day, 'marked', coalesce(a.marked, 0), 'rate', a.rate)
    order by dr.day
  ), '[]'::jsonb)
  into v_attendance_trend
  from date_range dr
  left join att_summary a on a.day = dr.day;

  -- 6. Grade entry summary
  if v_sem.id is not null then
    select jsonb_build_object(
      'assignments', count(*),
      'with_assessments', count(*) filter (where g.assessments > 0),
      'scores_entered', coalesce(sum(g.scores_entered), 0),
      'scores_expected', coalesce(sum(g.scores_expected), 0)
    )
    into v_grade_entry
    from public.grade_entry_status(p_school_id, v_sem.id) g;
  else
    v_grade_entry := jsonb_build_object('assignments', 0, 'with_assessments', 0, 'scores_entered', 0, 'scores_expected', 0);
  end if;

  v_result := jsonb_build_object(
    'students_active', coalesce(v_students_active, 0),
    'students_total',  coalesce(v_students_total, 0),
    'students_unplaced', coalesce(v_students_unplaced, 0),
    'teachers',  coalesce(v_teachers, 0),
    'classes',   coalesce(v_classes, 0),
    'subjects',  coalesce(v_subjects, 0),
    'current_semester', case when v_sem.id is null then null else jsonb_build_object(
        'id', v_sem.id, 'name', v_sem.name, 'starts_on', v_sem.starts_on, 'ends_on', v_sem.ends_on) end,
    'registered_this_semester', coalesce(v_registered_this_semester, 0),
    'attendance_today', coalesce(v_attendance_today, jsonb_build_object('classes', 0, 'submitted', 0, 'draft', 0, 'not_started', 0)),
    'attendance_trend', coalesce(v_attendance_trend, '[]'::jsonb),
    'grade_entry', coalesce(v_grade_entry, jsonb_build_object('assignments', 0, 'with_assessments', 0, 'scores_entered', 0, 'scores_expected', 0))
  );

  return v_result;
end;
$$;

grant execute on function public.headmaster_dashboard(uuid, date) to authenticated, service_role;


-- -----------------------------------------------------------------------------
-- 4. Optimized teacher_dashboard
-- -----------------------------------------------------------------------------
create or replace function public.teacher_dashboard(p_school_id uuid, p_date date default current_date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_sem uuid;
  v_sem_name text;
begin
  if not (private.is_headmaster(p_school_id) or private.is_member(p_school_id) or private.is_super_admin()) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;

  select id, name into v_sem, v_sem_name
  from public.semesters
  where school_id = p_school_id and is_current
  limit 1;

  return jsonb_build_object(
    'current_semester_id', v_sem,
    'current_semester', v_sem_name,
    'classes', coalesce((
      select jsonb_agg(x.obj order by x.level_order, x.class_name)
      from (
        select c.level_order, private.class_label(c.name, c.section) as class_name,
               jsonb_build_object(
                 'class_id', c.id, 'class_name', private.class_label(c.name, c.section),
                 'is_class_teacher', bool_or(ta.subject_id is null),
                 'subjects', coalesce(jsonb_agg(jsonb_build_object('subject_id', s.id, 'subject_name', s.name)
                                      order by s.name) filter (where s.id is not null), '[]'::jsonb),
                 'students', coalesce(cst.active_students, 0),
                 'attendance_status', coalesce(se.status, 'not_started')
               ) as obj
        from public.teacher_assignments ta
        join public.classes c on c.id = ta.class_id
        left join public.subjects s on s.id = ta.subject_id
        left join lateral (
          select count(*)::int as active_students
          from public.students st
          where st.school_id = p_school_id and st.current_class_id = c.id and st.enrollment_status = 'active'
        ) cst on true
        left join public.attendance_sessions se on se.class_id = c.id and se.attendance_date = p_date and se.school_id = p_school_id
        where ta.teacher_id = auth.uid() and ta.school_id = p_school_id
        group by c.id, c.level_order, c.name, c.section, cst.active_students, se.status
      ) x
    ), '[]'::jsonb),
    'grade_tasks', coalesce((
      select jsonb_agg(to_jsonb(g))
      from public.grade_entry_status(p_school_id, v_sem) g
      where exists (
        select 1 from public.teacher_assignments ta
        where ta.teacher_id = auth.uid() and ta.school_id = p_school_id
          and ta.class_id = g.class_id and ta.subject_id = g.subject_id
      )
    ), '[]'::jsonb)
  );
end;
$$;

grant execute on function public.teacher_dashboard(uuid, date) to authenticated, service_role;


-- -----------------------------------------------------------------------------
-- 5. Optimized platform_dashboard
-- -----------------------------------------------------------------------------
create or replace function public.platform_dashboard()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_super_admin() then
    raise exception 'Not authorised' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'schools_total', (select count(*) from public.schools),
    'schools_active', (select count(*) from public.schools where status = 'active'),
    'schools_inactive', (select count(*) from public.schools where status <> 'active'),
    'students_active', (select count(*) from public.students where enrollment_status = 'active'),
    'registered_current', (
      select count(*)
      from public.student_enrollments e
      where e.status <> 'voided'
        and exists (select 1 from public.semesters s where s.id = e.semester_id and s.is_current)
    ),
    'teachers', (select count(*) from public.school_memberships where role = 'teacher' and status = 'active'),
    'billing_current', (
      select jsonb_build_object(
        'records', count(*),
        'due', coalesce(sum(b.amount_due), 0),
        'paid', coalesce(sum(b.amount_paid), 0),
        'balance', coalesce(sum(b.balance), 0),
        'renewed', count(*) filter (where b.amount_due > 0 and b.balance <= 0),
        'pending', count(*) filter (where b.balance > 0 and (b.due_date is null or b.due_date >= current_date)),
        'overdue', count(*) filter (where b.balance > 0 and b.due_date < current_date))
      from public.semester_billing b
      join public.semesters s on s.id = b.semester_id
      where s.is_current),
    'schools_without_billing', (
      select count(*)
      from public.schools sc
      join public.semesters s on s.school_id = sc.id and s.is_current
      where sc.status = 'active'
        and not exists (select 1 from public.semester_billing b where b.semester_id = s.id)),
    'recent_activity', coalesce((
      select jsonb_agg(x) from (
        select a.id, a.created_at, a.action, a.entity_type, a.actor_role, sc.name as school_name,
               coalesce(nullif(p.full_name, ''), p.email) as actor_name
        from public.audit_logs a
        left join public.schools sc on sc.id = a.school_id
        left join public.profiles p on p.id = a.actor_id
        order by a.created_at desc limit 12) x), '[]'::jsonb)
  );
end;
$$;

grant execute on function public.platform_dashboard() to authenticated, service_role;


-- -----------------------------------------------------------------------------
-- 6. Instant School Fees Summary RPC
-- -----------------------------------------------------------------------------
create or replace function public.school_dashboard_fees_summary(p_school_id uuid, p_semester_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_structures jsonb;
  v_total_charged numeric(14,2) := 0;
  v_total_discounted numeric(14,2) := 0;
  v_total_paid numeric(14,2) := 0;
  v_charges_count integer := 0;
  v_structures_count integer := 0;
begin
  if not (private.is_headmaster(p_school_id) or private.is_member(p_school_id) or private.is_super_admin()) then
    raise exception 'Not authorised' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'amount', amount)), '[]'::jsonb),
         count(*)
  into v_structures, v_structures_count
  from public.fee_structures
  where school_id = p_school_id and semester_id = p_semester_id;

  select coalesce(sum(amount), 0), coalesce(sum(discount_amount), 0), count(*)
  into v_total_charged, v_total_discounted, v_charges_count
  from public.student_fee_charges
  where school_id = p_school_id and semester_id = p_semester_id;

  select coalesce(sum(amount), 0)
  into v_total_paid
  from public.student_fee_payments
  where school_id = p_school_id and semester_id = p_semester_id and status = 'valid';

  return jsonb_build_object(
    'structuresCount', v_structures_count,
    'structures', v_structures,
    'totalCharged', v_total_charged,
    'totalDiscounted', v_total_discounted,
    'netCharged', greatest(0, v_total_charged - v_total_discounted),
    'totalPaid', v_total_paid,
    'balance', greatest(0, (v_total_charged - v_total_discounted) - v_total_paid),
    'hasCharges', (v_charges_count > 0)
  );
end;
$$;

grant execute on function public.school_dashboard_fees_summary(uuid, uuid) to authenticated, service_role;




-- -----------------------------------------------------------------------------
-- MIGRATION: 20261120000016_authorize_billing_enforcement.sql
-- -----------------------------------------------------------------------------

-- Migration: 20261120000016_authorize_billing_enforcement.sql
-- Description: Authorize the billing-enforcement RPC (Finding H-4)
-- Enforces that caller must be super admin, headmaster of the target school, or service_role / system.

create or replace function public.check_and_enforce_school_billing_status(p_school_id uuid)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_current_sem     record;
  v_cfg             record;
  v_main_invoice    record;
  v_price           numeric(10,2) := 3.00;
  v_student_count   integer := 0;
  v_subtotal        numeric(12,2);
  v_discount        numeric(12,2) := 0.00;
  v_markup          numeric(12,2) := 0.00;
  v_total           numeric(12,2);
  v_issue_date      date;
  v_due_date        date;
  v_grace_end       date;
  v_period_label    text;
  v_inv_number      text;
  v_days_into_term  integer := 0;
  v_is_overdue      boolean := false;
  v_has_unpaid      boolean := false;
  v_school_status   text;
  v_topup_pending   integer := 0;
begin
  -- Caller authorization check: only super admin, headmaster of the school, or service_role/system
  if not (coalesce((select auth.role()), '') = 'service_role'
          or (select auth.uid()) is null
          or private.is_super_admin()
          or private.is_member_any_school_status(p_school_id, array['headmaster'])) then
    raise exception 'Unauthorized: cannot enforce billing for this school' using errcode = '42501';
  end if;

  select status into v_school_status from public.schools where id = p_school_id;
  if not found then
    return jsonb_build_object('error', 'School not found');
  end if;

  -- Load billing config
  select * into v_cfg from public.school_billing_configs where school_id = p_school_id;
  if found then
    v_price := coalesce(v_cfg.price_per_student, 3.00);
  else
    insert into public.school_billing_configs (school_id, price_per_student, billing_frequency, status)
    values (p_school_id, 3.00, 'term', 'active')
    returning * into v_cfg;
    v_price := 3.00;
  end if;

  -- Find current semester
  select s.id, s.starts_on, s.name, ay.name as academic_year_name
  into v_current_sem
  from public.semesters s
  left join public.academic_years ay on ay.id = s.academic_year_id
  where s.school_id = p_school_id and s.is_current = true
  limit 1;

  if v_current_sem.id is not null and v_current_sem.starts_on is not null then
    v_days_into_term := current_date - v_current_sem.starts_on;
    v_grace_end := v_current_sem.starts_on + interval '30 days';

    -- Update billing config with grace period end
    update public.school_billing_configs
    set grace_period_end = v_grace_end,
        term_started_at = v_current_sem.starts_on,
        updated_at = now()
    where school_id = p_school_id
      and (grace_period_end is distinct from v_grace_end or term_started_at is distinct from v_current_sem.starts_on);

    -- Check if main term invoice exists
    select * into v_main_invoice
    from public.semester_billing
    where school_id = p_school_id
      and semester_id = v_current_sem.id
      and (is_topup is false or is_topup is null)
    limit 1;

    -- Day 30 Invoice Generation:
    -- If 30 or more days into the term and no main invoice exists yet, snapshot and issue Day 30 invoice!
    if v_days_into_term >= 30 and v_main_invoice.id is null then
      v_issue_date := v_grace_end;
      v_due_date := v_issue_date + interval '7 days';

      -- Snapshot active students as of Day 30
      v_student_count := public.school_active_student_snapshot(p_school_id, v_current_sem.id, v_issue_date);
      if v_student_count = 0 then
        -- Count current active students if snapshot is 0
        select count(*) into v_student_count
        from public.students
        where school_id = p_school_id and enrollment_status = 'active';
      end if;

      v_period_label := v_current_sem.name || coalesce(' · ' || v_current_sem.academic_year_name, '');
      v_inv_number := 'INV-' || to_char(v_issue_date, 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));
      v_subtotal := v_student_count * v_price;

      if v_cfg.discount_type = 'percentage' and v_cfg.discount_value > 0 then
        v_discount := round(v_subtotal * (v_cfg.discount_value / 100.0), 2);
      elsif v_cfg.discount_type = 'fixed' and v_cfg.discount_value > 0 then
        v_discount := least(v_subtotal, v_cfg.discount_value);
      end if;

      if v_cfg.pass_fee_markup and v_cfg.fee_markup_percent > 0 then
        v_markup := round((v_subtotal - v_discount) * (v_cfg.fee_markup_percent / 100.0), 2);
      end if;

      v_total := v_subtotal - v_discount + v_markup;

      insert into public.semester_billing (
        school_id,
        semester_id,
        billing_frequency,
        period_label,
        student_count,
        price_per_student,
        currency,
        discount_amount,
        fee_markup_amount,
        total_payable,
        due_date,
        grace_period_end,
        invoice_number,
        snapshot_date,
        issue_date,
        is_topup,
        subscription_status,
        last_calculated_at
      ) values (
        p_school_id,
        v_current_sem.id,
        'term',
        v_period_label,
        v_student_count,
        v_price,
        'GHS',
        v_discount,
        v_markup,
        v_total,
        v_due_date,
        v_grace_end,
        v_inv_number,
        v_issue_date,
        v_issue_date,
        false,
        'awaiting_payment',
        now()
      )
      returning * into v_main_invoice;
    end if;
  end if;

  -- Calculate pending top-up students count
  select coalesce(sum(student_count), 0)
  into v_topup_pending
  from public.semester_billing
  where school_id = p_school_id
    and is_topup = true
    and amount_paid < coalesce(total_payable, amount_due);

  update public.school_billing_configs
  set pending_topup_count = v_topup_pending
  where school_id = p_school_id
    and pending_topup_count is distinct from v_topup_pending;

  -- Check if ANY invoice (main or top-up) is overdue and unpaid
  -- Due date has passed and balance > 0
  select exists (
    select 1
    from public.semester_billing
    where school_id = p_school_id
      and due_date < current_date
      and amount_paid < coalesce(total_payable, amount_due)
  ) into v_is_overdue;

  -- Check if has any unpaid invoices currently issued
  select exists (
    select 1
    from public.semester_billing
    where school_id = p_school_id
      and amount_paid < coalesce(total_payable, amount_due)
  ) into v_has_unpaid;

  -- Access Rule Enforcement:
  -- If overdue: suspend school immediately
  -- If paid or in grace period without overdue invoices: keep/restore school active
  if v_is_overdue then
    if v_school_status <> 'suspended' then
      update public.schools
      set status = 'suspended', updated_at = now()
      where id = p_school_id;
    end if;

    update public.school_billing_configs
    set status = 'payment_overdue', updated_at = now()
    where school_id = p_school_id and status <> 'payment_overdue';
  else
    -- Not overdue. If school was suspended due to billing, restore it to active!
    if v_school_status = 'suspended' then
      update public.schools
      set status = 'active', updated_at = now()
      where id = p_school_id;
    end if;

    if v_days_into_term < 30 and v_main_invoice.id is null then
      update public.school_billing_configs
      set status = 'active', updated_at = now()
      where school_id = p_school_id and status <> 'active';
    elsif v_has_unpaid then
      update public.school_billing_configs
      set status = 'awaiting_payment', updated_at = now()
      where school_id = p_school_id and status <> 'awaiting_payment';
    else
      update public.school_billing_configs
      set status = 'active', updated_at = now()
      where school_id = p_school_id and status <> 'active';
    end if;
  end if;

  return jsonb_build_object(
    'school_id', p_school_id,
    'school_status', case when v_is_overdue then 'suspended' else 'active' end,
    'in_grace_period', (v_days_into_term < 30),
    'grace_period_end', v_grace_end,
    'days_into_term', v_days_into_term,
    'days_remaining_in_grace', greatest(0, 30 - v_days_into_term),
    'is_overdue', v_is_overdue,
    'has_unpaid', v_has_unpaid,
    'pending_topup_count', v_topup_pending
  );
end $$;

grant execute on function public.check_and_enforce_school_billing_status to authenticated, service_role;



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261120000017_lockdown_school_logos_bucket.sql
-- -----------------------------------------------------------------------------

-- Migration: 20261120000017_lockdown_school_logos_bucket.sql
-- Description: Lock down school-logos storage bucket (Finding H-2)
-- 1. Disallow SVG in allowed_mime_types
-- 2. Restrict INSERT/UPDATE/DELETE policies to headmasters of the school or super admins

-- Remove SVG from allowed mime types on school-logos bucket
update storage.buckets
set allowed_mime_types = array['image/png', 'image/jpeg', 'image/webp', 'image/gif']
where id = 'school-logos';

-- Drop existing upload/update/delete policies
drop policy if exists "Authorized users can upload school logos" on storage.objects;
drop policy if exists "Authorized users can update school logos" on storage.objects;
drop policy if exists "Authorized users can delete school logos" on storage.objects;
drop policy if exists "headmaster or super admin upload own school logo" on storage.objects;
drop policy if exists "headmaster or super admin update own school logo" on storage.objects;
drop policy if exists "headmaster or super admin delete own school logo" on storage.objects;

-- Recreate policies scoped strictly to headmaster of the school or super admin
create policy "headmaster or super admin upload own school logo" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'school-logos'
    and ((storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$')
    and (
      private.is_headmaster(((storage.foldername(name))[1])::uuid)
      or (select private.is_super_admin())
    )
  );

create policy "headmaster or super admin update own school logo" on storage.objects
  for update to authenticated
  using (
    bucket_id = 'school-logos'
    and ((storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$')
    and (
      private.is_headmaster(((storage.foldername(name))[1])::uuid)
      or (select private.is_super_admin())
    )
  )
  with check (
    bucket_id = 'school-logos'
    and ((storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$')
    and (
      private.is_headmaster(((storage.foldername(name))[1])::uuid)
      or (select private.is_super_admin())
    )
  );

create policy "headmaster or super admin delete own school logo" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'school-logos'
    and ((storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$')
    and (
      private.is_headmaster(((storage.foldername(name))[1])::uuid)
      or (select private.is_super_admin())
    )
  );



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261120000018_whatsapp_report_shares_expiry.sql
-- -----------------------------------------------------------------------------

-- Migration: 20261120000018_whatsapp_report_shares_expiry.sql
-- Description: Add expiry timestamp to whatsapp_report_shares (Finding H-1)

alter table public.whatsapp_report_shares
  add column if not exists expires_at timestamptz not null default (now() + interval '30 days');

-- Backfill existing rows to created_at + 30 days
update public.whatsapp_report_shares
set expires_at = created_at + interval '30 days';



-- -----------------------------------------------------------------------------
-- MIGRATION: 20261120000019_update_billing_price_10_cedis.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 19: Update Billing Price to GH₵ 10.00 per student per semester/term
-- =============================================================================

-- 1. Update platform default settings to GHS 10.00
update public.platform_settings
set price_per_student = 10.00,
    updated_at = now()
where id = true;

-- Ensure schema default in platform_settings is 10.00
alter table public.platform_settings
  alter column price_per_student set default 10.00;

-- 2. Update default price in school_billing_configs table
alter table public.school_billing_configs
  alter column price_per_student set default 10.00;

-- Update existing configs that were on default rates (3.00 or 5.00)
update public.school_billing_configs
set price_per_student = 10.00,
    updated_at = now()
where price_per_student in (3.00, 5.00);

-- 3. Update future school billing provisioning trigger
create or replace function private.provision_school_billing_config()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_default_price numeric(10,2) := 10.00;
  v_due_days integer := 14;
begin
  select coalesce(price_per_student, 10.00)
    into v_default_price
    from public.platform_settings
   where id = true;

  insert into public.school_billing_configs (
    school_id,
    price_per_student,
    billing_frequency,
    billing_start_date,
    next_billing_date,
    due_days,
    grace_period_days,
    status
  ) values (
    new.id,
    v_default_price,
    'term',
    current_date,
    current_date,
    v_due_days,
    30,
    'active'
  ) on conflict (school_id) do nothing;

  return new;
end;
$$;

-- 4. Update check_and_enforce_school_billing_status with 10.00 fallback
create or replace function public.check_and_enforce_school_billing_status(p_school_id uuid)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_current_sem     record;
  v_cfg             record;
  v_main_invoice    record;
  v_price           numeric(10,2) := 10.00;
  v_student_count   integer := 0;
  v_subtotal        numeric(12,2);
  v_discount        numeric(12,2) := 0.00;
  v_markup          numeric(12,2) := 0.00;
  v_total           numeric(12,2);
  v_issue_date      date;
  v_due_date        date;
  v_grace_end       date;
  v_period_label    text;
  v_inv_number      text;
  v_days_into_term  integer := 0;
  v_is_overdue      boolean := false;
  v_has_unpaid      boolean := false;
  v_school_status   text;
  v_topup_pending   integer := 0;
begin
  -- Caller authorization check: only super admin, headmaster of the school, or service_role/system
  if not (coalesce((select auth.role()), '') = 'service_role'
          or (select auth.uid()) is null
          or private.is_super_admin()
          or private.is_member_any_school_status(p_school_id, array['headmaster'])) then
    raise exception 'Unauthorized: cannot enforce billing for this school' using errcode = '42501';
  end if;

  select status into v_school_status from public.schools where id = p_school_id;
  if not found then
    return jsonb_build_object('error', 'School not found');
  end if;

  -- Load billing config
  select * into v_cfg from public.school_billing_configs where school_id = p_school_id;
  if found then
    v_price := coalesce(v_cfg.price_per_student, 10.00);
  else
    insert into public.school_billing_configs (school_id, price_per_student, billing_frequency, status)
    values (p_school_id, 10.00, 'term', 'active')
    returning * into v_cfg;
    v_price := 10.00;
  end if;

  -- Find current semester
  select s.id, s.starts_on, s.name, ay.name as academic_year_name
  into v_current_sem
  from public.semesters s
  left join public.academic_years ay on ay.id = s.academic_year_id
  where s.school_id = p_school_id and s.is_current = true
  limit 1;

  if v_current_sem.id is not null and v_current_sem.starts_on is not null then
    v_days_into_term := current_date - v_current_sem.starts_on;
    v_grace_end := v_current_sem.starts_on + interval '30 days';

    -- Update billing config with grace period end
    update public.school_billing_configs
    set grace_period_end = v_grace_end,
        term_started_at = v_current_sem.starts_on,
        updated_at = now()
    where school_id = p_school_id
      and (grace_period_end is distinct from v_grace_end or term_started_at is distinct from v_current_sem.starts_on);

    -- Check if main term invoice exists
    select * into v_main_invoice
    from public.semester_billing
    where school_id = p_school_id
      and semester_id = v_current_sem.id
      and (is_topup is false or is_topup is null)
    limit 1;

    -- Day 30 Invoice Generation:
    if v_days_into_term >= 30 and v_main_invoice.id is null then
      v_issue_date := v_grace_end;
      v_due_date := v_issue_date + interval '7 days';

      -- Snapshot active students as of Day 30
      v_student_count := public.school_active_student_snapshot(p_school_id, v_current_sem.id, v_issue_date);
      if v_student_count = 0 then
        select count(*) into v_student_count
        from public.students
        where school_id = p_school_id and enrollment_status = 'active';
      end if;

      v_period_label := v_current_sem.name || coalesce(' · ' || v_current_sem.academic_year_name, '');
      v_inv_number := 'INV-' || to_char(v_issue_date, 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));
      v_subtotal := v_student_count * v_price;

      if v_cfg.discount_type = 'percentage' and v_cfg.discount_value > 0 then
        v_discount := round(v_subtotal * (v_cfg.discount_value / 100.0), 2);
      elsif v_cfg.discount_type = 'fixed' and v_cfg.discount_value > 0 then
        v_discount := least(v_subtotal, v_cfg.discount_value);
      end if;

      if v_cfg.pass_fee_markup and v_cfg.fee_markup_percent > 0 then
        v_markup := round((v_subtotal - v_discount) * (v_cfg.fee_markup_percent / 100.0), 2);
      end if;

      v_total := v_subtotal - v_discount + v_markup;

      insert into public.semester_billing (
        school_id,
        semester_id,
        billing_frequency,
        period_label,
        student_count,
        price_per_student,
        currency,
        discount_amount,
        fee_markup_amount,
        total_payable,
        due_date,
        grace_period_end,
        invoice_number,
        snapshot_date,
        issue_date,
        is_topup,
        subscription_status,
        last_calculated_at
      ) values (
        p_school_id,
        v_current_sem.id,
        'term',
        v_period_label,
        v_student_count,
        v_price,
        'GHS',
        v_discount,
        v_markup,
        v_total,
        v_due_date,
        v_grace_end,
        v_inv_number,
        v_issue_date,
        v_issue_date,
        false,
        'awaiting_payment',
        now()
      )
      returning * into v_main_invoice;
    end if;
  end if;

  -- Calculate pending top-up students count
  select coalesce(sum(student_count), 0)
  into v_topup_pending
  from public.semester_billing
  where school_id = p_school_id
    and is_topup = true
    and amount_paid < coalesce(total_payable, amount_due);

  update public.school_billing_configs
  set pending_topup_count = v_topup_pending
  where school_id = p_school_id
    and pending_topup_count is distinct from v_topup_pending;

  -- Check if ANY invoice (main or top-up) is overdue and unpaid
  select exists (
    select 1
    from public.semester_billing
    where school_id = p_school_id
      and due_date < current_date
      and amount_paid < coalesce(total_payable, amount_due)
  ) into v_is_overdue;

  -- Check if has any unpaid invoices currently issued
  select exists (
    select 1
    from public.semester_billing
    where school_id = p_school_id
      and amount_paid < coalesce(total_payable, amount_due)
  ) into v_has_unpaid;

  -- Access Rule Enforcement
  if v_is_overdue then
    if v_school_status <> 'suspended' then
      update public.schools
      set status = 'suspended', updated_at = now()
      where id = p_school_id;
    end if;

    update public.school_billing_configs
    set status = 'payment_overdue', updated_at = now()
    where school_id = p_school_id and status <> 'payment_overdue';
  else
    if v_school_status = 'suspended' then
      update public.schools
      set status = 'active', updated_at = now()
      where id = p_school_id;
    end if;

    if v_days_into_term < 30 and v_main_invoice.id is null then
      update public.school_billing_configs
      set status = 'active', updated_at = now()
      where school_id = p_school_id and status <> 'active';
    elsif v_has_unpaid then
      update public.school_billing_configs
      set status = 'awaiting_payment', updated_at = now()
      where school_id = p_school_id and status <> 'awaiting_payment';
    else
      update public.school_billing_configs
      set status = 'active', updated_at = now()
      where school_id = p_school_id and status <> 'active';
    end if;
  end if;

  return jsonb_build_object(
    'school_id', p_school_id,
    'school_status', case when v_is_overdue then 'suspended' else 'active' end,
    'in_grace_period', (v_days_into_term < 30),
    'grace_period_end', v_grace_end,
    'days_into_term', v_days_into_term,
    'days_remaining_in_grace', greatest(0, 30 - v_days_into_term),
    'is_overdue', v_is_overdue,
    'has_unpaid', v_has_unpaid,
    'pending_topup_count', v_topup_pending
  );
end $$;

grant execute on function public.check_and_enforce_school_billing_status to authenticated, service_role;

-- 5. Update top-up billing trigger fallback price
create or replace function private.on_student_created_topup_billing()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_current_sem    record;
  v_main_invoice   record;
  v_cfg            record;
  v_price          numeric(10,2) := 10.00;
  v_inv_num        text;
  v_due_date       date;
  v_period_label   text;
begin
  if new.enrollment_status <> 'active' then
    return new;
  end if;

  if tg_op = 'UPDATE' and old.enrollment_status = 'active' then
    return new;
  end if;

  select s.id, s.name, ay.name as academic_year_name, s.starts_on
  into v_current_sem
  from public.semesters s
  left join public.academic_years ay on ay.id = s.academic_year_id
  where s.school_id = new.school_id and s.is_current = true
  limit 1;

  if v_current_sem.id is null then
    return new;
  end if;

  select * into v_main_invoice
  from public.semester_billing
  where school_id = new.school_id
    and semester_id = v_current_sem.id
    and (is_topup is false or is_topup is null)
  limit 1;

  if v_main_invoice.id is null then
    return new;
  end if;

  if new.admission_date is not null and v_main_invoice.snapshot_date is not null and new.admission_date <= v_main_invoice.snapshot_date then
    return new;
  end if;

  select * into v_cfg from public.school_billing_configs where school_id = new.school_id;
  v_price := coalesce(v_main_invoice.price_per_student, v_cfg.price_per_student, 10.00);

  v_due_date := current_date + interval '7 days';
  v_inv_num := 'TOP-' || to_char(current_date, 'YYMM') || '-' || upper(substring(replace(gen_random_uuid()::text, '-', '') from 1 for 6));
  v_period_label := 'Top-up Invoice (+1 Student) · ' || v_current_sem.name || coalesce(' · ' || v_current_sem.academic_year_name, '');

  insert into public.semester_billing (
    school_id,
    semester_id,
    parent_billing_id,
    billing_frequency,
    period_label,
    student_count,
    price_per_student,
    currency,
    discount_amount,
    fee_markup_amount,
    total_payable,
    due_date,
    invoice_number,
    is_topup,
    subscription_status,
    last_calculated_at
  ) values (
    new.school_id,
    v_current_sem.id,
    v_main_invoice.id,
    'term',
    v_period_label,
    1,
    v_price,
    'GHS',
    0.00,
    0.00,
    v_price,
    v_due_date,
    v_inv_num,
    true,
    'awaiting_payment',
    now()
  );

  update public.school_billing_configs
  set pending_topup_count = coalesce(pending_topup_count, 0) + 1,
      updated_at = now()
  where school_id = new.school_id;

  return new;
end;
$$;




-- -----------------------------------------------------------------------------
-- MIGRATION: 20261127000020_secure_auth_sessions.sql
-- -----------------------------------------------------------------------------

-- =============================================================================
-- Migration 20: Secure Auth Sessions, Rotation, Reuse Detection, Lockout & Audit
-- =============================================================================
-- Security decisions:
--  * Refresh tokens are NEVER stored in plaintext; only SHA-256 hex digests
--    are persisted so a database read leak cannot be used to mint sessions.
--  * Each session is bound to a single tenant_id (school_id), or NULL only for
--    platform super_admin sessions.
--  * family_id links all rotated refresh tokens originating from one login so
--    reuse of an already-rotated token revokes the entire family immediately.
--  * All tables are locked down behind RLS; only service_role (server-side
--    Vercel API handlers) can read or write session/lockout state.
-- =============================================================================

-- 1. Server-side sessions & rotating refresh token families
create table if not exists public.auth_sessions (
  id                 uuid primary key default gen_random_uuid(),
  family_id          uuid not null default gen_random_uuid(),
  user_id            uuid not null references auth.users(id) on delete cascade,
  tenant_id          uuid references public.schools(id) on delete cascade,
  role               text not null check (role in ('super_admin', 'headmaster', 'teacher')),
  refresh_token_hash text not null unique,
  csrf_token_hash    text not null,
  ip_address         text,
  user_agent         text,
  last_activity_at   timestamptz not null default now(),
  expires_at         timestamptz not null, -- 8-hour absolute session ceiling
  rotated_at         timestamptz,          -- non-null once this refresh token has been rotated
  revoked_at         timestamptz,
  revoke_reason      text,
  created_at         timestamptz not null default now()
);

create index if not exists auth_sessions_user_active_idx
  on public.auth_sessions (user_id, revoked_at)
  where revoked_at is null;

create index if not exists auth_sessions_family_idx
  on public.auth_sessions (family_id);

create index if not exists auth_sessions_expires_idx
  on public.auth_sessions (expires_at);

-- 2. Rate limiting log for login attempts (per email + per IP)
create table if not exists public.auth_login_attempts (
  id           bigint generated always as identity primary key,
  email        text not null,
  ip_address   text not null,
  succeeded    boolean not null default false,
  attempted_at timestamptz not null default now()
);

create index if not exists auth_login_attempts_email_idx
  on public.auth_login_attempts (lower(email), attempted_at desc);

create index if not exists auth_login_attempts_ip_idx
  on public.auth_login_attempts (ip_address, attempted_at desc);

-- 3. Account lockout state after repeated failed login attempts
create table if not exists public.auth_account_locks (
  email        text primary key,
  failed_count integer not null default 0,
  locked_until timestamptz,
  updated_at   timestamptz not null default now()
);

-- 4. Security event log (login, logout, failed-auth, reuse, timeout, tenant mismatch)
create table if not exists public.auth_events (
  id         bigint generated always as identity primary key,
  user_id    uuid references auth.users(id) on delete set null,
  email      text,
  tenant_id  uuid,
  session_id uuid,
  event_type text not null,
  ip_address text,
  user_agent text,
  metadata   jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists auth_events_user_idx
  on public.auth_events (user_id, created_at desc);

create index if not exists auth_events_type_idx
  on public.auth_events (event_type, created_at desc);

-- 5. Short-lived single-use re-authentication challenges for sensitive actions
create table if not exists public.reauth_challenges (
  id         uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.auth_sessions(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  action     text not null check (action in ('delete_record', 'change_fees', 'export_students', 'manage_users')),
  token_hash text not null unique,
  expires_at timestamptz not null,
  used_at    timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists reauth_challenges_session_idx
  on public.reauth_challenges (session_id, action, expires_at);

-- 6. Strict Row-Level Security: lock down all auth tables from anon/authenticated
alter table public.auth_sessions enable row level security;
alter table public.auth_login_attempts enable row level security;
alter table public.auth_account_locks enable row level security;
alter table public.auth_events enable row level security;
alter table public.reauth_challenges enable row level security;

revoke all on public.auth_sessions from anon, authenticated;
revoke all on public.auth_login_attempts from anon, authenticated;
revoke all on public.auth_account_locks from anon, authenticated;
revoke all on public.auth_events from anon, authenticated;
revoke all on public.reauth_challenges from anon, authenticated;

-- Allow platform super admins to read auth_events for security auditing
drop policy if exists "super_admin_read_auth_events" on public.auth_events;
create policy "super_admin_read_auth_events"
  on public.auth_events
  for select
  to authenticated
  using (private.is_super_admin());

grant select on public.auth_events to authenticated;


