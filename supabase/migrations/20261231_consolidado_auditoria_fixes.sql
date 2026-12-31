-- =====================================================================
-- MIGRACIÓN CONSOLIDADA DE AUDITORÍA Y CORRECCIÓN DE ESQUEMA / RLS
-- =====================================================================
-- Fundación Principio & Fin
-- Ejecutar una vez en Supabase > SQL Editor al reactivar el proyecto.
-- Script 100% idempotente:
--   1. Agrega columnas opcionales faltantes en `course_enrollments` y `profiles`.
--   2. Actualiza `public.is_admin()` para cubrir roles `admin` y `coordinador`.
--   3. Corrige el trigger `trigger_auto_link_user_on_enrollment` a AFTER INSERT
--      para evitar error 42501 RLS cuando un anónimo usa un email ya registrado.
--   4. Garantiza políticas RLS en `course_enrollments` para registro público,
--      consulta propia y gestión administrativa.
--   5. Vincula matrículas huérfanas existentes por coincidencia de correo.
-- =====================================================================

-- 1. Columnas faltantes usadas por /inscripcion y /portal/ajustes
ALTER TABLE public.course_enrollments
  ADD COLUMN IF NOT EXISTS birth_date date,
  ADD COLUMN IF NOT EXISTS guardian_name text;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS birth_date date;

-- 2. Función auxiliar is_admin (compatible con admin y coordinador)
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT COALESCE(
    (SELECT role IN ('admin', 'coordinador') FROM public.profiles WHERE id = auth.uid()),
    false
  );
$$;

-- 3. Trigger AFTER INSERT para vincular user_id por email sin chocar con RLS WITH CHECK
CREATE OR REPLACE FUNCTION public.auto_link_user_on_enrollment_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_profile_id uuid;
BEGIN
  IF NEW.user_id IS NULL AND NEW.email IS NOT NULL AND NEW.email <> '' THEN
    SELECT id INTO v_profile_id
    FROM public.profiles
    WHERE LOWER(email) = LOWER(NEW.email)
    LIMIT 1;

    IF v_profile_id IS NOT NULL THEN
      UPDATE public.course_enrollments
      SET user_id = v_profile_id
      WHERE id = NEW.id AND user_id IS NULL;
    END IF;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trigger_auto_link_user_on_enrollment ON public.course_enrollments;
CREATE TRIGGER trigger_auto_link_user_on_enrollment
  AFTER INSERT ON public.course_enrollments
  FOR EACH ROW
  EXECUTE FUNCTION public.auto_link_user_on_enrollment_insert();

-- 4. Políticas RLS para `course_enrollments`
ALTER TABLE public.course_enrollments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "enrollments_insert_pub" ON public.course_enrollments;
DROP POLICY IF EXISTS enrollments_insert_pub ON public.course_enrollments;
CREATE POLICY "enrollments_insert_pub" ON public.course_enrollments
  FOR INSERT TO anon, authenticated
  WITH CHECK (
    status = 'pendiente'
    AND (user_id IS NULL OR user_id = auth.uid() OR public.is_admin())
  );

DROP POLICY IF EXISTS "enrollments_select_own" ON public.course_enrollments;
DROP POLICY IF EXISTS enrollments_select_own ON public.course_enrollments;
CREATE POLICY "enrollments_select_own" ON public.course_enrollments
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    OR LOWER(email) = LOWER(auth.jwt() ->> 'email')
    OR public.is_admin()
  );

DROP POLICY IF EXISTS "enrollments_update_own" ON public.course_enrollments;
DROP POLICY IF EXISTS enrollments_update_own ON public.course_enrollments;
CREATE POLICY "enrollments_update_own" ON public.course_enrollments
  FOR UPDATE TO authenticated
  USING (
    user_id = auth.uid()
    OR (user_id IS NULL AND LOWER(email) = LOWER(auth.jwt() ->> 'email'))
    OR public.is_admin()
  )
  WITH CHECK (
    user_id = auth.uid()
    OR public.is_admin()
  );

DROP POLICY IF EXISTS "enrollments_admin_all" ON public.course_enrollments;
DROP POLICY IF EXISTS enrollments_admin_all ON public.course_enrollments;
CREATE POLICY "enrollments_admin_all" ON public.course_enrollments
  FOR ALL TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- 5. Backfill seguro para inscripciones históricas huérfanas
UPDATE public.course_enrollments e
SET user_id = p.id
FROM public.profiles p
WHERE e.user_id IS NULL
  AND e.email IS NOT NULL
  AND LOWER(e.email) = LOWER(p.email);
