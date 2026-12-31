-- =====================================================================
-- PERMISOS RLS PARA INSCRIPCIÓN A CURSOS (course_enrollments)
-- =====================================================================
-- Fundación Principio & Fin
-- Permite que visitantes anónimos y usuarios autenticados puedan registrar
-- su postulación/inscripción a los talleres comunitarios en estado 'pendiente'.
-- Ejecutar en Supabase > SQL Editor
-- =====================================================================

-- 0. Función auxiliar is_admin (compatible con admin y coordinador)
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

ALTER TABLE public.course_enrollments ENABLE ROW LEVEL SECURITY;

-- 1. Reemplazar trigger BEFORE INSERT por AFTER INSERT para evitar conflictos RLS (42501)
-- cuando un usuario anónimo envía un correo que ya existe en public.profiles.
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

-- 2. Permitir inserción de inscripciones para visitantes anónimos y usuarios autenticados
DROP POLICY IF EXISTS "enrollments_insert_pub" ON public.course_enrollments;
CREATE POLICY "enrollments_insert_pub" ON public.course_enrollments 
  FOR INSERT TO anon, authenticated
  WITH CHECK (
    status = 'pendiente' 
    AND (user_id IS NULL OR user_id = auth.uid() OR public.is_admin())
  );

-- 3. Asegurar que el estudiante autenticado pueda consultar sus inscripciones por user_id o email
DROP POLICY IF EXISTS "enrollments_select_own" ON public.course_enrollments;
CREATE POLICY "enrollments_select_own" ON public.course_enrollments
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    OR LOWER(email) = LOWER(auth.jwt() ->> 'email')
    OR public.is_admin()
  );

-- 4. Acceso total para administradores
DROP POLICY IF EXISTS "enrollments_admin_all" ON public.course_enrollments;
CREATE POLICY "enrollments_admin_all" ON public.course_enrollments
  FOR ALL TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());
