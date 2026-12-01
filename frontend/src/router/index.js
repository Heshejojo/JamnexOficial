// Define las rutas y centraliza autenticación y redirecciones por permiso.
import { createRouter, createWebHistory } from 'vue-router';
import { useAuthStore } from '../stores/auth';

const routes = [
  {
    path: '/',
    name: 'dashboard',
    component: () => import('../views/DashboardView.vue'),
    meta: { requiresAuth: true, permiso: 'dashboard' },
  },
  {
    path: '/dispositivos',
    name: 'dispositivos',
    component: () => import('../views/DispositivosView.vue'),
    meta: { requiresAuth: true, permiso: 'dispositivos' },
  },
  {
    path: '/sims',
    name: 'sims',
    component: () => import('../views/SimsView.vue'),
    meta: { requiresAuth: true, permiso: 'sims' },
  },
  {
    path: '/usuarios',
    name: 'usuarios',
    component: () => import('../views/UsuariosView.vue'),
    meta: { requiresAuth: true, permiso: 'usuarios' },
  },
  {
    path: '/actualizaciones',
    name: 'actualizaciones',
    component: () => import('../views/ActualizacionesView.vue'),
    meta: { requiresAuth: true, adminOnly: true },
  },
  {
    path: '/zonas',
    name: 'zonas',
    component: () => import('../views/ZonasView.vue'),
    meta: { requiresAuth: true, permiso: 'zonas' },
  },
  {
    path: '/sin-acceso',
    name: 'sin-acceso',
    component: () => import('../views/NoAccessView.vue'),
    meta: { requiresAuth: true },
  },
  {
    path: '/login',
    name: 'login',
    component: () => import('../views/LoginView.vue'),
  },
];

const router = createRouter({
  history: createWebHistory(),
  routes,
});

router.beforeEach(async (to) => {
  const auth = useAuthStore();
  if (to.meta.requiresAuth && !auth.token) return '/login';
  // Se refresca el usuario antes de autorizar para no depender de permisos cacheados.
  if (to.meta.requiresAuth) await auth.fetchCurrentUser();
  if (to.meta.requiresAuth && !auth.token) return '/login';
  if (
    to.meta.adminOnly
    && !auth.user?.is_superuser
    && auth.user?.rol?.nombre?.toUpperCase() !== 'ADMIN'
  ) return '/sin-acceso';

  const permission = to.meta.permiso;
  if (
    !permission
    || !auth.user
    || auth.user.is_superuser
    || auth.user.rol?.nombre?.toUpperCase() === 'CONSULTA'
  ) return true;
  if (auth.user.permisos?.[permission] === true) return true;

  const allowedRoutes = [
    { permiso: 'dashboard', path: '/' },
    { permiso: 'dispositivos', path: '/dispositivos' },
    { permiso: 'sims', path: '/sims' },
    { permiso: 'zonas', path: '/zonas' },
    { permiso: 'usuarios', path: '/usuarios' },
  ];
  const fallback = allowedRoutes.find(({ permiso }) => auth.user.permisos?.[permiso] === true);
  if (fallback && fallback.path !== to.path) return fallback.path;
  return '/sin-acceso';
});

export default router;
