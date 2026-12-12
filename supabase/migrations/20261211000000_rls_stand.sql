-- =====================================================================
-- QR Pretium — RLS para la vertical Stand
-- Archivo: supabase/migrations/20261211000000_rls_stand.sql
-- Fecha: 2026-12-11
--
-- QUÉ HACE
--   1. Crea un interruptor `seguridad_panel.modo_estricto` (por defecto FALSE).
--   2. Crea sesiones de panel (`panel_sesiones`) con token hasheado y vencimiento.
--   3. Crea funciones de login/logout para organizador y expositor.
--   4. Crea una vista pública de expositores sin password/token.
--   5. Crea RPCs para reservas públicas y lectura por token.
--   6. Habilita RLS y crea políticas para las 32 tablas de la vertical.
--   7. Agrega triggers para que un expositor no pueda cambiarse estado/token/stand.
--
-- CÓMO SE USA
--   PASO 1: pegar TODO este archivo en el SQL Editor de Supabase y ejecutar.
--           Con `modo_estricto = false` el comportamiento actual NO cambia:
--           las políticas permiten el acceso anónimo como hasta hoy.
--   PASO 2: adaptar el frontend (ver checklist al final) y recién entonces:
--             update public.seguridad_panel
--                set modo_estricto = true, actualizado_at = now();
--           Si algo falla, se revierte al instante con:
--             update public.seguridad_panel set modo_estricto = false;
--
-- IMPORTANTE
--   - Este script NO cambia contraseñas ni las hashea: `organizadores.password_hash`
--     y `standargentina.password` siguen comparándose en texto plano.
--   - No hay rate limiting en los logins. Agregarlo es un paso posterior.
--   - Revisar antes `select * from pg_policies where schemaname='public';`
--     Si hay políticas previas con otros nombres, pueden seguir aplicando.
-- =====================================================================

begin;

-- =====================================================================
-- 0. INTERRUPTOR DE MODO ESTRICTO
-- =====================================================================
create table if not exists public.seguridad_panel (
    id boolean primary key default true,
    modo_estricto boolean not null default false,
    actualizado_at timestamptz not null default now(),
    constraint seguridad_panel_single_row check (id)
);

insert into public.seguridad_panel (id, modo_estricto)
values (true, false)
on conflict (id) do nothing;

alter table public.seguridad_panel enable row level security;
revoke all on public.seguridad_panel from anon, authenticated;

create or replace function public.modo_estricto()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select coalesce((select modo_estricto from public.seguridad_panel where id), false)
$$;

revoke all on function public.modo_estricto() from public;
grant execute on function public.modo_estricto() to anon, authenticated;

-- =====================================================================
-- 0.1 DESTINATARIO INDIVIDUAL DE MENSAJES
--     comunicaciones.id/destinatario_id son uuid; standargentina.id es bigint.
-- =====================================================================
alter table public.comunicaciones
    add column if not exists destinatario_expositor_id bigint;

create index if not exists comunicaciones_destinatario_expositor_idx
    on public.comunicaciones (destinatario_expositor_id)
    where destinatario_expositor_id is not null;

-- =====================================================================
-- 0.2 LAYOUT DE VIDRIERA DEL EXPOSITOR
--     filas/columnas son dimensiones numéricas, no JSON.
-- =====================================================================
alter table public.standargentina
    add column if not exists filas_vidriera integer default 5,
    add column if not exists columnas_vidriera integer default 5;

-- =====================================================================
-- 1. SESIONES DE PANEL
--    El cliente manda el token en el header `x-panel-token`.
--    En la tabla solo se guarda el SHA-256 del token.
--    Organizador y expositor tienen IDs de distinto tipo:
--      organizadores.id = uuid, standargentina.id = bigint.
-- =====================================================================
do $$
begin
    if exists (
        select 1 from information_schema.columns
        where table_schema = 'public'
          and table_name = 'panel_sesiones'
          and column_name = 'ref_id'
    ) then
        drop table public.panel_sesiones;
    end if;
end;
$$;

create table if not exists public.panel_sesiones (
    token_hash text primary key,
    rol text not null check (rol in ('organizador', 'expositor')),
    organizador_id uuid,
    expositor_id bigint,
    expira_at timestamptz not null,
    created_at timestamptz not null default now(),
    constraint panel_sesiones_ref_check check (
        (rol = 'organizador' and organizador_id is not null and expositor_id is null)
        or (rol = 'expositor' and expositor_id is not null and organizador_id is null)
    )
);

create index if not exists panel_sesiones_expira_idx on public.panel_sesiones (expira_at);

alter table public.panel_sesiones enable row level security;
revoke all on public.panel_sesiones from anon, authenticated;

create or replace function public.panel_sesion()
returns table (rol text, organizador_id uuid, expositor_id bigint)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select s.rol, s.organizador_id, s.expositor_id
    from public.panel_sesiones s
    where s.token_hash = encode(
        sha256(convert_to(
            coalesce(
                nullif(current_setting('request.headers', true), '')::json ->> 'x-panel-token',
                ''
            ),
            'utf8'
        )),
        'hex'
    )
      and s.expira_at > now()
    limit 1
$$;

create or replace function public.panel_rol()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select rol from public.panel_sesion() limit 1
$$;

create or replace function public.panel_organizador_id()
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select organizador_id
    from public.panel_sesion()
    where rol = 'organizador'
    limit 1
$$;

create or replace function public.panel_expositor_id()
returns bigint
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select expositor_id
    from public.panel_sesion()
    where rol = 'expositor'
    limit 1
$$;

create or replace function public.es_organizador()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select exists (select 1 from public.panel_sesion() where rol = 'organizador')
$$;

create or replace function public.es_expositor()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select exists (select 1 from public.panel_sesion() where rol = 'expositor')
$$;

create or replace function public.es_mi_feria(p_feria uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select exists (
        select 1
        from public.ferias f
        where f.id = p_feria
          and f.organizador_id = public.panel_organizador_id()
    )
$$;

create or replace function public.feria_del_expositor()
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select e.feria_id
    from public.standargentina e
    where e.id = public.panel_expositor_id()
    limit 1
$$;

revoke all on function public.panel_sesion() from public;
revoke all on function public.panel_rol() from public;
revoke all on function public.panel_organizador_id() from public;
revoke all on function public.panel_expositor_id() from public;
revoke all on function public.es_organizador() from public;
revoke all on function public.es_expositor() from public;
revoke all on function public.es_mi_feria(uuid) from public;
revoke all on function public.feria_del_expositor() from public;

grant execute on function public.panel_sesion() to anon, authenticated;
grant execute on function public.panel_rol() to anon, authenticated;
grant execute on function public.panel_organizador_id() to anon, authenticated;
grant execute on function public.panel_expositor_id() to anon, authenticated;
grant execute on function public.es_organizador() to anon, authenticated;
grant execute on function public.es_expositor() to anon, authenticated;
grant execute on function public.es_mi_feria(uuid) to anon, authenticated;
grant execute on function public.feria_del_expositor() to anon, authenticated;

-- =====================================================================
-- 2. LOGIN / LOGOUT / PERFIL
-- =====================================================================

create or replace function public.login_organizador(p_email text, p_password text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_org public.organizadores%rowtype;
    v_raw text;
begin
    if coalesce(trim(p_email), '') = '' or coalesce(p_password, '') = '' then
        raise exception 'Completá email y contraseña' using errcode = '22023';
    end if;

    -- NOTA: password_hash se compara en texto plano (estado actual).
    select * into v_org
    from public.organizadores
    where lower(email) = lower(trim(p_email))
      and password_hash = p_password
    limit 1;

    if not found then
        raise exception 'Email o contraseña incorrectos' using errcode = '28000';
    end if;

    delete from public.panel_sesiones where expira_at < now();

    v_raw := replace(gen_random_uuid()::text, '-', '')
             || replace(gen_random_uuid()::text, '-', '');

    insert into public.panel_sesiones (token_hash, rol, organizador_id, expositor_id, expira_at)
    values (
        encode(sha256(convert_to(v_raw, 'utf8')), 'hex'),
        'organizador',
        v_org.id,
        null,
        now() + interval '12 hours'
    );

    return jsonb_build_object(
        'token', v_raw,
        'id', v_org.id::text,
        'nombre_empresa', v_org.nombre_empresa
    );
end;
$$;

create or replace function public.login_expositor_token(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_exp public.standargentina%rowtype;
    v_raw text;
begin
    if coalesce(trim(p_token), '') = '' then
        raise exception 'Link de acceso inválido' using errcode = '22023';
    end if;

    select * into v_exp
    from public.standargentina
    where token_acceso = trim(p_token)
      and estado_registro = 'activo'
    limit 1;

    if not found then
        raise exception 'El acceso todavía no está habilitado o el link no es válido'
            using errcode = '28000';
    end if;

    delete from public.panel_sesiones where expira_at < now();

    v_raw := replace(gen_random_uuid()::text, '-', '')
             || replace(gen_random_uuid()::text, '-', '');

    insert into public.panel_sesiones (token_hash, rol, organizador_id, expositor_id, expira_at)
    values (
        encode(sha256(convert_to(v_raw, 'utf8')), 'hex'),
        'expositor',
        null,
        v_exp.id,
        now() + interval '12 hours'
    );

    return jsonb_build_object('token', v_raw, 'id', v_exp.id::text);
end;
$$;

create or replace function public.login_expositor_password(p_email text, p_password text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_exp public.standargentina%rowtype;
    v_raw text;
begin
    if coalesce(trim(p_email), '') = '' or coalesce(p_password, '') = '' then
        raise exception 'Completá email y contraseña' using errcode = '22023';
    end if;

    select * into v_exp
    from public.standargentina
    where lower(mail) = lower(trim(p_email))
      and password = p_password
      and estado_registro = 'activo'
    limit 1;

    if not found then
        raise exception 'Email o contraseña incorrectos, o el acceso no está habilitado'
            using errcode = '28000';
    end if;

    delete from public.panel_sesiones where expira_at < now();

    v_raw := replace(gen_random_uuid()::text, '-', '')
             || replace(gen_random_uuid()::text, '-', '');

    insert into public.panel_sesiones (token_hash, rol, organizador_id, expositor_id, expira_at)
    values (
        encode(sha256(convert_to(v_raw, 'utf8')), 'hex'),
        'expositor',
        null,
        v_exp.id,
        now() + interval '12 hours'
    );

    return jsonb_build_object('token', v_raw, 'id', v_exp.id::text);
end;
$$;

create or replace function public.cerrar_sesion_panel()
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    delete from public.panel_sesiones
    where token_hash = encode(
        sha256(convert_to(
            coalesce(
                nullif(current_setting('request.headers', true), '')::json ->> 'x-panel-token',
                ''
            ),
            'utf8'
        )),
        'hex'
    );
end;
$$;

create or replace function public.panel_yo()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
    v_rol text;
    v_org_id uuid;
    v_exp_id bigint;
    v_exp jsonb;
begin
    select rol, organizador_id, expositor_id into v_rol, v_org_id, v_exp_id from public.panel_sesion();

    if v_rol is null then
        return null;
    end if;

    if v_rol = 'organizador' then
        return (
            select jsonb_build_object(
                'id', o.id,
                'nombre_empresa', o.nombre_empresa,
                'email', o.email,
                'telefono', o.telefono,
                'web', o.web,
                'descripcion', o.descripcion,
                'direccion', o.direccion,
                'cuit', o.cuit
            )
            from public.organizadores o
            where o.id = v_org_id
        );
    end if;

    select (to_jsonb(e) - 'password' - 'token_acceso' - 'clave_acceso_organizador')
           || jsonb_build_object(
                'stands', (
                    select jsonb_build_object('numero', s.numero, 'pabellon_id', s.pabellon_id)
                    from public.stands s
                    where s.id = e.stand_id
                )
              )
    into v_exp
    from public.standargentina e
    where e.id = v_exp_id;

    return v_exp;
end;
$$;

create or replace function public.marcar_mensaje_leido(p_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_ref bigint;
begin
    select expositor_id into v_ref
    from public.panel_sesion()
    where rol = 'expositor';

    if v_ref is null then
        raise exception 'Sesión inválida' using errcode = '28000';
    end if;

    update public.comunicaciones c
       set leido = true
     where c.id = p_id
       and (
            c.destinatario_expositor_id = v_ref
            or (
                c.destinatario_expositor_id is null
                and c.grupo_destinatario = 'Expositores'
                and (
                    c.feria_id is null
                    or c.feria_id in (
                        select e.feria_id from public.standargentina e where e.id = v_ref
                    )
                )
            )
       );

    if not found then
        raise exception 'Mensaje no encontrado' using errcode = 'P0002';
    end if;
end;
$$;

revoke all on function public.login_organizador(text, text) from public;
revoke all on function public.login_expositor_token(text) from public;
revoke all on function public.login_expositor_password(text, text) from public;
revoke all on function public.cerrar_sesion_panel() from public;
revoke all on function public.panel_yo() from public;
revoke all on function public.marcar_mensaje_leido(uuid) from public;

grant execute on function public.login_organizador(text, text) to anon, authenticated;
grant execute on function public.login_expositor_token(text) to anon, authenticated;
grant execute on function public.login_expositor_password(text, text) to anon, authenticated;
grant execute on function public.cerrar_sesion_panel() to anon, authenticated;
grant execute on function public.panel_yo() to anon, authenticated;
grant execute on function public.marcar_mensaje_leido(uuid) to anon, authenticated;

-- =====================================================================
-- 3. VISTA PÚBLICA Y RPCs DE RESERVA
-- =====================================================================

-- Catálogo público: solo expositores activos y sin columnas sensibles.
create or replace view public.vw_expositores_publicos as
select
    id, feria_id, pabellon_id, stand_id,
    empresa_stand, rubro, coalesce(descripcion, descripcion_org) as descripcion, logo,
    direccion, telefono, whatsapp, web, mail,
    color, promocion_stand, evento_stand, sector,
    ciudad, provincia, pais, tipo_empresa
from public.standargentina
where estado_registro = 'activo';

revoke all on public.vw_expositores_publicos from public;
grant select on public.vw_expositores_publicos to anon, authenticated;

-- Datos de una invitación por token (para reserva-stand).
create or replace function public.datos_reserva_token(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
    v_exp public.standargentina%rowtype;
begin
    select * into v_exp
    from public.standargentina
    where token_acceso = trim(p_token)
    limit 1;

    if not found then
        raise exception 'El link no es válido' using errcode = '28000';
    end if;

    return jsonb_build_object(
        'id', v_exp.id,
        'feria_id', v_exp.feria_id,
        'pabellon_id', v_exp.pabellon_id,
        'stand_id', v_exp.stand_id,
        'empresa_stand', v_exp.empresa_stand,
        'cuit', v_exp.cuit,
        'responsable', v_exp.responsable,
        'rubro', v_exp.rubro,
        'telefono', v_exp.telefono,
        'mail', v_exp.mail,
        'plan_contratado', v_exp.plan_contratado,
        'descripcion', coalesce(v_exp.descripcion, v_exp.descripcion_org),
        'requerimientos', v_exp.requerimientos,
        'tipo_tramite', v_exp.tipo_tramite,
        'comprobante_url', v_exp.comprobante_url,
        'estado_registro', v_exp.estado_registro
    );
end;
$$;

-- Reserva pública sin token (seleccionar-stand.html).
create or replace function public.crear_reserva_publica(
    p_feria uuid,
    p_pabellon uuid,
    p_stand uuid,
    p_datos jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_stand public.stands%rowtype;
    v_exp_id bigint;
    v_token text;
    v_estado text;
begin
    if jsonb_typeof(p_datos) <> 'object' then
        raise exception 'Datos inválidos' using errcode = '22023';
    end if;

    if coalesce(trim(p_datos ->> 'empresa_stand'), '') = '' then
        raise exception 'Falta la empresa' using errcode = '22023';
    end if;

    if coalesce(trim(p_datos ->> 'mail'), '') = '' then
        raise exception 'Falta el email' using errcode = '22023';
    end if;

    select * into v_stand
    from public.stands
    where id = p_stand
    for update;

    if not found then
        raise exception 'Stand inexistente' using errcode = 'P0002';
    end if;

    if v_stand.pabellon_id <> p_pabellon then
        raise exception 'El stand no pertenece al pabellón' using errcode = '22023';
    end if;

    if not exists (
        select 1 from public.pabellones p
        where p.id = p_pabellon and p.feria_id = p_feria
    ) then
        raise exception 'El pabellón no pertenece a la feria' using errcode = '22023';
    end if;

    if coalesce(v_stand.estado, 'libre') <> 'libre' then
        raise exception 'El stand ya no está disponible' using errcode = 'P0001';
    end if;

    if exists (
        select 1 from public.standargentina e
        where e.stand_id = p_stand
          and e.estado_registro in ('pendiente', 'activo')
    ) then
        raise exception 'El stand ya tiene una reserva en curso' using errcode = 'P0001';
    end if;

    v_token := replace(gen_random_uuid()::text, '-', '')
               || replace(gen_random_uuid()::text, '-', '');

    insert into public.standargentina (
        feria_id, pabellon_id, stand_id,
        empresa_stand, cuit, responsable, rubro, telefono, mail,
        plan_contratado, descripcion, requerimientos, password,
        tipo_tramite, comprobante_url, estado_registro, token_acceso
    ) values (
        p_feria, p_pabellon, p_stand,
        trim(p_datos ->> 'empresa_stand'),
        nullif(trim(coalesce(p_datos ->> 'cuit', '')), ''),
        nullif(trim(coalesce(p_datos ->> 'responsable', '')), ''),
        nullif(trim(coalesce(p_datos ->> 'rubro', '')), ''),
        nullif(trim(coalesce(p_datos ->> 'telefono', '')), ''),
        trim(p_datos ->> 'mail'),
        nullif(trim(coalesce(p_datos ->> 'plan_contratado', '')), ''),
        nullif(trim(coalesce(p_datos ->> 'descripcion', p_datos ->> 'descripcion_org', '')), ''),
        nullif(trim(coalesce(p_datos ->> 'requerimientos', '')), ''),
        nullif(trim(coalesce(p_datos ->> 'password', '')), ''),
        coalesce(nullif(trim(coalesce(p_datos ->> 'tipo_tramite', '')), ''), 'reserva'),
        nullif(trim(coalesce(p_datos ->> 'comprobante_url', '')), ''),
        'pendiente',
        v_token
    )
    returning id into v_exp_id;

    v_estado := case
        when p_datos ->> 'tipo_tramite' = 'pago' then 'pagado'
        else 'reservado'
    end;

    update public.stands set estado = v_estado where id = p_stand;

    return jsonb_build_object(
        'ok', true,
        'expositor_id', v_exp_id,
        'token_acceso', v_token
    );
end;
$$;

-- Completar una reserva iniciada con link mágico (reserva-stand.html).
create or replace function public.completar_reserva_token(
    p_token text,
    p_feria uuid,
    p_pabellon uuid,
    p_stand uuid,
    p_datos jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_exp public.standargentina%rowtype;
    v_stand public.stands%rowtype;
    v_estado text;
begin
    if jsonb_typeof(p_datos) <> 'object' then
        raise exception 'Datos inválidos' using errcode = '22023';
    end if;

    select * into v_exp
    from public.standargentina
    where token_acceso = trim(p_token)
    for update;

    if not found then
        raise exception 'El link no es válido' using errcode = '28000';
    end if;

    if v_exp.estado_registro is not null
       and v_exp.estado_registro not in ('pendiente_invitacion', 'pendiente') then
        raise exception 'Esta invitación ya fue utilizada' using errcode = 'P0001';
    end if;

    if v_exp.feria_id is distinct from p_feria then
        raise exception 'La feria no coincide con la invitación' using errcode = '22023';
    end if;

    if v_exp.pabellon_id is not null and v_exp.pabellon_id <> p_pabellon then
        raise exception 'El pabellón no coincide con la invitación' using errcode = '22023';
    end if;

    if coalesce(trim(p_datos ->> 'empresa_stand'), '') = '' then
        raise exception 'Falta la empresa' using errcode = '22023';
    end if;

    if coalesce(trim(p_datos ->> 'mail'), '') = '' then
        raise exception 'Falta el email' using errcode = '22023';
    end if;

    select * into v_stand
    from public.stands
    where id = p_stand
    for update;

    if not found then
        raise exception 'Stand inexistente' using errcode = 'P0002';
    end if;

    if v_stand.pabellon_id <> p_pabellon then
        raise exception 'El stand no pertenece al pabellón' using errcode = '22023';
    end if;

    if coalesce(v_stand.estado, 'libre') <> 'libre'
       and v_exp.stand_id is distinct from p_stand then
        raise exception 'El stand ya no está disponible' using errcode = 'P0001';
    end if;

    if v_exp.stand_id is not null and v_exp.stand_id <> p_stand then
        update public.stands
           set estado = 'libre'
         where id = v_exp.stand_id
           and estado in ('reservado', 'pagado');
    end if;

    update public.standargentina
       set feria_id = p_feria,
           pabellon_id = p_pabellon,
           stand_id = p_stand,
           empresa_stand = trim(p_datos ->> 'empresa_stand'),
           cuit = nullif(trim(coalesce(p_datos ->> 'cuit', '')), ''),
           responsable = nullif(trim(coalesce(p_datos ->> 'responsable', '')), ''),
           rubro = nullif(trim(coalesce(p_datos ->> 'rubro', '')), ''),
           telefono = nullif(trim(coalesce(p_datos ->> 'telefono', '')), ''),
           mail = trim(p_datos ->> 'mail'),
           plan_contratado = nullif(trim(coalesce(p_datos ->> 'plan_contratado', '')), ''),
           descripcion = nullif(trim(coalesce(p_datos ->> 'descripcion', p_datos ->> 'descripcion_org', '')), ''),
           requerimientos = nullif(trim(coalesce(p_datos ->> 'requerimientos', '')), ''),
           password = coalesce(nullif(trim(p_datos ->> 'password'), ''), password),
           tipo_tramite = coalesce(nullif(trim(coalesce(p_datos ->> 'tipo_tramite', '')), ''), 'reserva'),
           comprobante_url = nullif(trim(coalesce(p_datos ->> 'comprobante_url', '')), ''),
           estado_registro = 'pendiente'
     where id = v_exp.id;

    v_estado := case
        when p_datos ->> 'tipo_tramite' = 'pago' then 'pagado'
        else 'reservado'
    end;

    update public.stands set estado = v_estado where id = p_stand;

    return jsonb_build_object(
        'ok', true,
        'expositor_id', v_exp.id,
        'token_acceso', v_exp.token_acceso
    );
end;
$$;

revoke all on function public.datos_reserva_token(text) from public;
revoke all on function public.crear_reserva_publica(uuid, uuid, uuid, jsonb) from public;
revoke all on function public.completar_reserva_token(text, uuid, uuid, uuid, jsonb) from public;

grant execute on function public.datos_reserva_token(text) to anon, authenticated;
grant execute on function public.crear_reserva_publica(uuid, uuid, uuid, jsonb) to anon, authenticated;
grant execute on function public.completar_reserva_token(text, uuid, uuid, uuid, jsonb) to anon, authenticated;

-- =====================================================================
-- 4. HABILITAR RLS EN TODAS LAS TABLAS DE LA VERTICAL
-- =====================================================================
alter table public.ferias enable row level security;
alter table public.pabellones enable row level security;
alter table public.stands enable row level security;
alter table public.standargentina enable row level security;
alter table public.standproductos enable row level security;
alter table public.reuniones_stand enable row level security;
alter table public.presentaciones_stand enable row level security;
alter table public.documentacion_stand enable row level security;
alter table public.organizadores enable row level security;
alter table public.eventos_calendario enable row level security;
alter table public.contactos enable row level security;
alter table public.agenda_tareas enable row level security;
alter table public.actores enable row level security;
alter table public.equipo_organizador enable row level security;
alter table public.documentos_feria enable row level security;
alter table public.sponsors_feria enable row level security;
alter table public.proveedores_feria enable row level security;
alter table public.comunicaciones enable row level security;
alter table public.tareas_evento enable row level security;
alter table public.servicios_feria enable row level security;
alter table public.inventario_feria enable row level security;
alter table public.categorias_mantenimiento enable row level security;
alter table public.mantenimiento_items enable row level security;
alter table public.planos_mantenimiento enable row level security;
alter table public.actividades_feria enable row level security;
alter table public.sustentabilidad_feria enable row level security;
alter table public.programa_feria enable row level security;
alter table public.personal_feria enable row level security;
alter table public.incidencias_feria enable row level security;
alter table public.planos_feria enable row level security;
alter table public.servicios_pabellon enable row level security;
alter table public.inventario_pabellon enable row level security;

-- =====================================================================
-- 5. POLÍTICAS
--    Patrón: `not modo_estricto()` mantiene el comportamiento actual.
--    Con modo estricto, solo pasa quien tiene sesión de panel válida.
-- =====================================================================

-- ------------------------- FERIAS / PABELLONES / STANDS -------------
drop policy if exists "ferias_public_read" on public.ferias;
create policy "ferias_public_read" on public.ferias
for select to anon, authenticated using (true);

drop policy if exists "ferias_panel_all" on public.ferias;
create policy "ferias_panel_all" on public.ferias
for all to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
)
with check (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
);

drop policy if exists "pabellones_public_read" on public.pabellones;
create policy "pabellones_public_read" on public.pabellones
for select to anon, authenticated using (true);

drop policy if exists "pabellones_panel_all" on public.pabellones;
create policy "pabellones_panel_all" on public.pabellones
for all to anon, authenticated
using (not public.modo_estricto() or public.es_mi_feria(feria_id))
with check (not public.modo_estricto() or public.es_mi_feria(feria_id));

drop policy if exists "stands_public_read" on public.stands;
create policy "stands_public_read" on public.stands
for select to anon, authenticated using (true);

drop policy if exists "stands_panel_all" on public.stands;
create policy "stands_panel_all" on public.stands
for all to anon, authenticated
using (
    not public.modo_estricto()
    or exists (
        select 1 from public.pabellones p
        where p.id = stands.pabellon_id
          and public.es_mi_feria(p.feria_id)
    )
)
with check (
    not public.modo_estricto()
    or exists (
        select 1 from public.pabellones p
        where p.id = stands.pabellon_id
          and public.es_mi_feria(p.feria_id)
    )
);

-- ------------------------- TABLAS CON feria_id ----------------------
-- servicios_feria, inventario_feria, categorias_mantenimiento,
-- actividades_feria, sustentabilidad_feria, programa_feria,
-- personal_feria, incidencias_feria, planos_feria
do $$
declare
    t text;
    tablas text[] := array[
        'servicios_feria',
        'inventario_feria',
        'categorias_mantenimiento',
        'actividades_feria',
        'sustentabilidad_feria',
        'programa_feria',
        'personal_feria',
        'incidencias_feria',
        'planos_feria'
    ];
begin
    foreach t in array tablas loop
        execute format('drop policy if exists %I on public.%I', t || '_panel_all', t);
        execute format(
            'create policy %I on public.%I for all to anon, authenticated
             using (not public.modo_estricto() or public.es_mi_feria(feria_id))
             with check (not public.modo_estricto() or public.es_mi_feria(feria_id))',
            t || '_panel_all', t
        );
    end loop;
end;
$$;

-- ------------------------- TABLAS CON organizador_id ----------------
-- eventos_calendario, contactos, agenda_tareas, actores,
-- equipo_organizador, documentos_feria, sponsors_feria, proveedores_feria
do $$
declare
    t text;
    tablas text[] := array[
        'eventos_calendario',
        'contactos',
        'agenda_tareas',
        'actores',
        'equipo_organizador',
        'documentos_feria',
        'sponsors_feria',
        'proveedores_feria'
    ];
begin
    foreach t in array tablas loop
        execute format('drop policy if exists %I on public.%I', t || '_panel_all', t);
        execute format(
            'create policy %I on public.%I for all to anon, authenticated
             using (not public.modo_estricto() or (public.es_organizador() and organizador_id = public.panel_organizador_id()))
             with check (not public.modo_estricto() or (public.es_organizador() and organizador_id = public.panel_organizador_id()))',
            t || '_panel_all', t
        );
    end loop;
end;
$$;

-- ------------------------- VÍA categoria_id -------------------------
-- mantenimiento_items, planos_mantenimiento
do $$
declare
    t text;
    tablas text[] := array['mantenimiento_items', 'planos_mantenimiento'];
begin
    foreach t in array tablas loop
        execute format('drop policy if exists %I on public.%I', t || '_panel_all', t);
        execute format(
            'create policy %I on public.%I for all to anon, authenticated
             using (
                not public.modo_estricto()
                or exists (
                    select 1 from public.categorias_mantenimiento c
                    where c.id = %I.categoria_id
                      and public.es_mi_feria(c.feria_id)
                )
             )
             with check (
                not public.modo_estricto()
                or exists (
                    select 1 from public.categorias_mantenimiento c
                    where c.id = %I.categoria_id
                      and public.es_mi_feria(c.feria_id)
                )
             )',
            t || '_panel_all', t, t, t
        );
    end loop;
end;
$$;

-- ------------------------- VÍA pabellon_id --------------------------
-- servicios_pabellon, inventario_pabellon
do $$
declare
    t text;
    tablas text[] := array['servicios_pabellon', 'inventario_pabellon'];
begin
    foreach t in array tablas loop
        execute format('drop policy if exists %I on public.%I', t || '_panel_all', t);
        execute format(
            'create policy %I on public.%I for all to anon, authenticated
             using (
                not public.modo_estricto()
                or exists (
                    select 1 from public.pabellones p
                    where p.id = %I.pabellon_id
                      and public.es_mi_feria(p.feria_id)
                )
             )
             with check (
                not public.modo_estricto()
                or exists (
                    select 1 from public.pabellones p
                    where p.id = %I.pabellon_id
                      and public.es_mi_feria(p.feria_id)
                )
             )',
            t || '_panel_all', t, t, t
        );
    end loop;
end;
$$;

-- ------------------------- VÍA evento_id ----------------------------
drop policy if exists "tareas_evento_panel_all" on public.tareas_evento;
create policy "tareas_evento_panel_all" on public.tareas_evento
for all to anon, authenticated
using (
    not public.modo_estricto()
    or (
        public.es_organizador()
        and exists (
            select 1 from public.eventos_calendario ev
            where ev.id = tareas_evento.evento_id
              and ev.organizador_id = public.panel_organizador_id()
        )
    )
)
with check (
    not public.modo_estricto()
    or (
        public.es_organizador()
        and exists (
            select 1 from public.eventos_calendario ev
            where ev.id = tareas_evento.evento_id
              and ev.organizador_id = public.panel_organizador_id()
        )
    )
);

-- ------------------------- EXPOSITOR: productos y agenda ------------
drop policy if exists "standproductos_public_read" on public.standproductos;
create policy "standproductos_public_read" on public.standproductos
for select to anon, authenticated using (true);

drop policy if exists "standproductos_panel_all" on public.standproductos;
create policy "standproductos_panel_all" on public.standproductos
for all to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_expositor() and expositor_id = public.panel_expositor_id())
    or (
        public.es_organizador()
        and exists (
            select 1 from public.standargentina e
            where e.id = standproductos.expositor_id
              and public.es_mi_feria(e.feria_id)
        )
    )
)
with check (
    not public.modo_estricto()
    or (public.es_expositor() and expositor_id = public.panel_expositor_id())
    or (
        public.es_organizador()
        and exists (
            select 1 from public.standargentina e
            where e.id = standproductos.expositor_id
              and public.es_mi_feria(e.feria_id)
        )
    )
);

-- reuniones_stand, presentaciones_stand, documentacion_stand
do $$
declare
    t text;
    tablas text[] := array[
        'reuniones_stand',
        'presentaciones_stand',
        'documentacion_stand'
    ];
begin
    foreach t in array tablas loop
        execute format('drop policy if exists %I on public.%I', t || '_panel_all', t);
        execute format(
            'create policy %I on public.%I for all to anon, authenticated
             using (
                not public.modo_estricto()
                or (public.es_expositor() and expositor_id = public.panel_expositor_id())
                or (
                    public.es_organizador()
                    and exists (
                        select 1 from public.standargentina e
                        where e.id = %I.expositor_id
                          and public.es_mi_feria(e.feria_id)
                    )
                )
             )
             with check (
                not public.modo_estricto()
                or (public.es_expositor() and expositor_id = public.panel_expositor_id())
                or (
                    public.es_organizador()
                    and exists (
                        select 1 from public.standargentina e
                        where e.id = %I.expositor_id
                          and public.es_mi_feria(e.feria_id)
                    )
                )
             )',
            t || '_panel_all', t, t, t
        );
    end loop;
end;
$$;

-- ------------------------- STANDARGENTINA ---------------------------
drop policy if exists "standargentina_select" on public.standargentina;
create policy "standargentina_select" on public.standargentina
for select to anon, authenticated
using (
    not public.modo_estricto()
    or public.es_mi_feria(feria_id)
    or (public.es_expositor() and id = public.panel_expositor_id())
);

drop policy if exists "standargentina_insert" on public.standargentina;
create policy "standargentina_insert" on public.standargentina
for insert to anon, authenticated
with check (
    not public.modo_estricto()
    or public.es_mi_feria(feria_id)
);

drop policy if exists "standargentina_update" on public.standargentina;
create policy "standargentina_update" on public.standargentina
for update to anon, authenticated
using (
    not public.modo_estricto()
    or public.es_mi_feria(feria_id)
    or (public.es_expositor() and id = public.panel_expositor_id())
)
with check (
    not public.modo_estricto()
    or public.es_mi_feria(feria_id)
    or (public.es_expositor() and id = public.panel_expositor_id())
);

drop policy if exists "standargentina_delete" on public.standargentina;
create policy "standargentina_delete" on public.standargentina
for delete to anon, authenticated
using (
    not public.modo_estricto()
    or public.es_mi_feria(feria_id)
);

-- ------------------------- ORGANIZADORES ----------------------------
drop policy if exists "organizadores_select" on public.organizadores;
create policy "organizadores_select" on public.organizadores
for select to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_organizador() and id = public.panel_organizador_id())
);

drop policy if exists "organizadores_update" on public.organizadores;
create policy "organizadores_update" on public.organizadores
for update to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_organizador() and id = public.panel_organizador_id())
)
with check (
    not public.modo_estricto()
    or (public.es_organizador() and id = public.panel_organizador_id())
);

drop policy if exists "organizadores_insert" on public.organizadores;
create policy "organizadores_insert" on public.organizadores
for insert to anon, authenticated
with check (not public.modo_estricto());

drop policy if exists "organizadores_delete" on public.organizadores;
create policy "organizadores_delete" on public.organizadores
for delete to anon, authenticated
using (not public.modo_estricto());

-- ------------------------- COMUNICACIONES ---------------------------
drop policy if exists "comunicaciones_select" on public.comunicaciones;
create policy "comunicaciones_select" on public.comunicaciones
for select to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
    or (
        public.es_expositor()
        and (
            destinatario_expositor_id = public.panel_expositor_id()
            or (
                destinatario_expositor_id is null
                and grupo_destinatario = 'Expositores'
                and (feria_id is null or feria_id = public.feria_del_expositor())
            )
        )
    )
);

drop policy if exists "comunicaciones_insert" on public.comunicaciones;
create policy "comunicaciones_insert" on public.comunicaciones
for insert to anon, authenticated
with check (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
);

drop policy if exists "comunicaciones_update" on public.comunicaciones;
create policy "comunicaciones_update" on public.comunicaciones
for update to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
)
with check (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
);

drop policy if exists "comunicaciones_delete" on public.comunicaciones;
create policy "comunicaciones_delete" on public.comunicaciones
for delete to anon, authenticated
using (
    not public.modo_estricto()
    or (public.es_organizador() and organizador_id = public.panel_organizador_id())
);

-- =====================================================================
-- 6. TRIGGERS DE PROTECCIÓN DE COLUMNAS
--    RLS es por fila, no por columna: un expositor podría cambiar
--    estado_registro o token_acceso en su propia fila. Estos triggers
--    lo impiden en modo estricto.
-- =====================================================================
create or replace function public.proteger_columnas_expositor()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    k text;
    v_cols text[] := array[
        'id', 'feria_id', 'pabellon_id', 'stand_id', 'estado_registro',
        'token_acceso', 'clave_acceso_organizador', 'password',
        'plan_contratado', 'comprobante_url', 'tipo_tramite',
        'requerimientos', 'cuit', 'created_at'
    ];
begin
    if not public.modo_estricto() then
        return new;
    end if;

    if public.panel_rol() is distinct from 'expositor' then
        return new;
    end if;

    foreach k in array v_cols loop
        if (to_jsonb(old) -> k) is distinct from (to_jsonb(new) -> k) then
            raise exception 'No podés modificar el campo %', k using errcode = '42501';
        end if;
    end loop;

    return new;
end;
$$;

create or replace function public.proteger_columnas_organizador()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    k text;
    v_cols text[] := array[
        'id', 'password_hash', 'licencia_activa',
        'fecha_vencimiento_licencia', 'created_at'
    ];
begin
    if not public.modo_estricto() then
        return new;
    end if;

    if public.panel_rol() is distinct from 'organizador' then
        return new;
    end if;

    foreach k in array v_cols loop
        if (to_jsonb(old) -> k) is distinct from (to_jsonb(new) -> k) then
            raise exception 'No podés modificar el campo %', k using errcode = '42501';
        end if;
    end loop;

    return new;
end;
$$;

revoke all on function public.proteger_columnas_expositor() from public;
revoke all on function public.proteger_columnas_organizador() from public;

drop trigger if exists trg_proteger_columnas_expositor on public.standargentina;
create trigger trg_proteger_columnas_expositor
before update on public.standargentina
for each row execute function public.proteger_columnas_expositor();

drop trigger if exists trg_proteger_columnas_organizador on public.organizadores;
create trigger trg_proteger_columnas_organizador
before update on public.organizadores
for each row execute function public.proteger_columnas_organizador();

-- =====================================================================
-- 7. VERIFICACIÓN Y PASO 2
-- =====================================================================
-- Revisar políticas creadas:
--   select tablename, policyname, cmd, roles
--   from pg_policies where schemaname = 'public'
--   order by tablename, policyname;
--
-- Estado del interruptor:
--   select * from public.seguridad_panel;
--
-- PASO 2 — SOLO después de adaptar el frontend:
--   update public.seguridad_panel
--      set modo_estricto = true, actualizado_at = now();
--
-- Rollback inmediato:
--   update public.seguridad_panel set modo_estricto = false;
--
-- CHECKLIST DE FRONTEND PARA PODER ACTIVARLO
--   [x] panelorg.html y adminstand.html: `let supabaseClient`, `setPanelToken` y header
--       `x-panel-token` después del login; sesión restaurada desde sessionStorage (2026-12-11).
--   [x] panelorg: login con rpc('login_organizador') y perfil con rpc('panel_yo') (2026-12-11).
--   [x] adminstand: login con rpc('login_expositor_token') / rpc('login_expositor_password')
--       y perfil con rpc('panel_yo') (2026-12-11).
--   [x] adminstand: marcar mensajes con rpc('marcar_mensaje_leido') con fallback legacy (2026-12-11).
--   [x] catalogostand: leer de vw_expositores_publicos en vez de standargentina (2026-12-11).
--   [x] seleccionar-stand: guardar con rpc('crear_reserva_publica'), con fallback legacy (2026-12-11).
--   [x] reserva-stand: leer con rpc('datos_reserva_token') y guardar con
--       rpc('completar_reserva_token'), con fallback legacy (2026-12-11).
--   [x] Logout: llamar rpc('cerrar_sesion_panel') y limpiar el token (2026-12-11).
-- =====================================================================

commit;
