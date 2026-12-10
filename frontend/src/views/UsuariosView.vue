<template>
  <!-- Gestiona cuentas y permisos; los perfiles de consulta solo pueden visualizar esta vista. -->
  <div class="crud-page">
    <header class="page-header"><div><p class="eyebrow">Administración de acceso</p><h2>Usuarios</h2><p class="page-caption">Gestiona cuentas, permisos y acceso al panel de control.</p></div><div class="topbar-actions"><span class="sync-state" :class="{ syncing: loading, failed: loadError }"><i></i>{{ loadError ? 'Sin conexión' : loading ? 'Sincronizando' : `Actualizado ${lastSync}` }}</span><button class="primary-btn" :disabled="loading" @click="load">Actualizar</button></div></header>
    <div class="grid-layout">
      <section v-if="!auth.isReadOnly" class="panel user-form-panel">
        <div class="panel-heading">
          <span class="panel-icon"><UserPlus class="ui-icon" aria-hidden="true" /></span>
          <div>
            <h3>{{ editing ? 'Editar usuario' : 'Agregar usuario' }}</h3>
            <p class="panel-intro">Define la cuenta, el rol, el perfil geográfico y sus accesos.</p>
          </div>
        </div>
        <form @submit.prevent="save">
          <input v-model="form.username" placeholder="Usuario" required />
          <div class="form-columns">
            <input v-model="form.first_name" placeholder="Nombre" required />
            <input v-model="form.last_name" placeholder="Apellido" required />
          </div>
          <input v-model="form.email" type="email" placeholder="Correo" required />
          <label class="directory-toggle">
            <input v-model="form.dir_activo" type="checkbox" @change="onDirectoryAuthChange" />
            <span>
              <strong>Directorio Activo</strong>
              <small>La cuenta usa autenticación externa.</small>
            </span>
          </label>
          <p v-if="form.dir_activo" class="directory-warning">
            Jamnex aún no tiene conexión de autenticación con Directorio Activo; esta cuenta no podrá iniciar sesión aquí hasta integrar ese servicio.
          </p>
          <label v-else class="password-field">
            <span>Contraseña</span>
            <input
              v-model="form.password"
              type="password"
              :required="passwordRequired"
              :placeholder="editing ? 'Dejar vacía para conservarla' : 'Contraseña'"
              autocomplete="new-password"
            />
            <small>Se guarda con el hash seguro del backend; no se almacena en texto plano.</small>
          </label>
          <label class="role-lock">
            <span>Rol asignado</span>
            <select v-model="form.rol_id" required>
              <option v-for="role in assignableRoles" :key="role.id" :value="role.id">{{ roleLabel(role.nombre) }}</option>
            </select>
          </label>
          <label v-if="canManageLocationAccess" class="role-lock">
            <span>Perfil geográfico</span>
            <select v-model="form.perfil" required @change="changeProfile">
              <option value="" disabled>Selecciona un perfil</option>
              <option value="NACIONAL">Nacional</option>
              <option value="DIVISIONAL">Divisional</option>
              <option value="AREA">Área</option>
              <option v-if="editing && form.perfil === 'PERSONALIZADO'" value="PERSONALIZADO">Personalizado (existente)</option>
            </select>
          </label>
          <p v-if="canManageLocationAccess && form.perfil === 'NACIONAL'" class="location-help">
            Acceso a todas las ubicaciones; no requiere seleccionar una.
          </p>
          <label v-if="canManageLocationAccess && form.perfil === 'DIVISIONAL'" class="role-lock">
            <span>División</span>
            <select
              :value="form.divisiones_acceso[0] ?? ''"
              required
              @change="setProfileLocation('division', $event.target.value)"
            >
              <option value="" disabled>Selecciona una división</option>
              <option v-for="location in divisions" :key="location.id" :value="location.id">{{ location.nombre }}</option>
            </select>
          </label>
          <label v-if="canManageLocationAccess && form.perfil === 'AREA'" class="role-lock">
            <span>Área / departamento</span>
            <select
              :value="form.departamentos_acceso[0] ?? ''"
              required
              @change="setProfileLocation('departamento', $event.target.value)"
            >
              <option value="" disabled>Selecciona un área</option>
              <option v-for="location in departments" :key="location.id" :value="location.id">
                {{ formatLocationOption('departamento', location) }}
              </option>
            </select>
          </label>
          <fieldset v-if="canManageLocationAccess && form.perfil === 'PERSONALIZADO'" class="location-access">
            <legend>Acceso geográfico</legend>
            <p class="location-help">Puedes asignar uno o varios niveles, y varias ubicaciones en cada nivel.</p>
            <div class="access-type-list">
              <label v-for="type in locationTypes" :key="type.key">
                <input
                  type="checkbox"
                  :checked="form.tipos_acceso_ubicacion.includes(type.key)"
                  @change="toggleAccessType(type.key, $event.target.checked)"
                />
                {{ type.label }}
              </label>
            </div>
            <div v-for="type in selectedLocationTypes" :key="type.key" class="location-picker">
              <label class="location-search-label">
                <span>{{ type.plural }} autorizadas</span>
                <input
                  v-model="locationSearch[type.key]"
                  type="search"
                  :placeholder="`Buscar ${type.plural.toLowerCase()}`"
                />
              </label>
              <div class="location-options">
                <label v-for="location in filteredLocations(type)" :key="location.id">
                  <input
                    type="checkbox"
                    :checked="form[type.field].includes(location.id)"
                    @change="toggleLocation(type.key, location.id, $event.target.checked)"
                  />
                  <span>{{ formatLocationOption(type.key, location) }}</span>
                </label>
                <small v-if="!filteredLocations(type).length">No hay ubicaciones disponibles.</small>
              </div>
            </div>
          </fieldset>
          <div class="permissions">
            <span class="field-label">Permisos de acceso</span>
            <label v-for="permission in permissionOptions" :key="permission.key">
              <input v-model="form.permisos[permission.key]" type="checkbox" :disabled="isConsultaRole" />{{ permission.label }}
            </label>
            <small v-if="isConsultaRole">Consulta puede ver todos los módulos, pero no modificarlos.</small>
          </div>
          <label class="role-lock">
            <span>Estado de la cuenta</span>
            <select v-model="form.activo">
              <option :value="true">Activo</option>
              <option :value="false">Inactivo</option>
            </select>
          </label>
          <p v-if="saveError" class="save-error">{{ saveError }}</p>
          <div class="actions-row">
            <button class="primary-btn" :disabled="loading">{{ editing ? 'Actualizar' : 'Guardar usuario' }}</button>
            <button v-if="editing" class="secondary-btn" type="button" @click="reset">Cancelar</button>
          </div>
        </form>
      </section>
      <section class="panel users-list-panel">
        <div class="panel-heading">
          <span class="panel-icon"><Users class="ui-icon" aria-hidden="true" /></span>
          <div>
            <h3>Usuarios</h3>
            <p class="panel-intro">{{ filtered.length }} cuentas registradas</p>
          </div>
          <span class="user-count">{{ filtered.length }}</span>
        </div>
        <input class="user-search" v-model="query" placeholder="Buscar usuario o correo" />
        <div class="list">
          <div v-for="item in filtered" :key="item.id" class="item-row">
            <div class="user-avatar">{{ (item.first_name || item.username || 'U').slice(0, 1).toUpperCase() }}</div>
            <div class="user-row-info">
              <strong>{{ item.username }}</strong>
              <small>{{ item.first_name }} {{ item.last_name }} · {{ item.email }}</small>
              <small>{{ roleLabel(item.rol?.nombre) }} · Perfil {{ profileLabel(item.perfil) }} · {{ item.dir_activo ? 'Directorio Activo' : 'Cuenta local' }}</small>
              <div class="permission-list">
                <span v-for="permission in visiblePermissions(item)" :key="permission.key">{{ permission.label }}</span>
              </div>
              <small v-if="canManageLocationAccess" class="assigned-location">{{ locationLabel(item) }}</small>
            </div>
            <span class="user-status" :class="item.activo ? 'active' : 'inactive'">
              <component :is="item.activo ? CircleCheck : CircleX" class="ui-icon status-icon" aria-hidden="true" />
              {{ item.activo ? 'Activo' : 'Inactivo' }}
            </span>
            <div v-if="!auth.isReadOnly" class="row-actions">
              <button class="edit-btn" title="Editar usuario" aria-label="Editar usuario" @click="edit(item)"><Pencil class="ui-icon" aria-hidden="true" /></button>
              <button class="delete-btn" title="Eliminar usuario" aria-label="Eliminar usuario" @click="remove(item)"><Trash2 class="ui-icon" aria-hidden="true" /></button>
            </div>
          </div>
        </div>
      </section>
    </div>
  </div>
</template>
<script setup>
import { computed, onMounted, reactive, ref, watch } from 'vue';
import { CircleCheck, CircleX, Pencil, Trash2, UserPlus, Users } from '@lucide/vue';
import api from '../services/api';
import { useAuthStore } from '../stores/auth';

const auth = useAuthStore();
const canManageLocationAccess = computed(() => {
  const role = auth.user?.rol?.nombre?.toUpperCase();
  return role === 'ADMIN' || (auth.user?.is_superuser && role !== 'CONSULTA');
});
const items = ref([]);
const roles = ref([]);
const divisions = ref([]);
const zones = ref([]);
const departments = ref([]);
const query = ref('');
const loading = ref(false);
const editing = ref(false);
const editingId = ref(null);
const originalDirActivo = ref(false);
const loadError = ref('');
const saveError = ref('');
const lastSync = ref('nunca');
const form = reactive({
  username: '',
  email: '',
  first_name: '',
  last_name: '',
  password: '',
  dir_activo: false,
  rol_id: null,
  perfil: '',
  activo: true,
  permisos: { dashboard: true, dispositivos: true, sims: true, usuarios: true, zonas: true },
  tipos_acceso_ubicacion: [],
  divisiones_acceso: [],
  zonas_acceso: [],
  departamentos_acceso: [],
});
const passwordRequired = computed(() =>
  !form.dir_activo && (!editing.value || originalDirActivo.value)
);
const locationTypes = [
  { key: 'division', label: 'Divisiones', plural: 'Divisiones', field: 'divisiones_acceso', options: 'divisions' },
  { key: 'zona', label: 'Zonas', plural: 'Zonas', field: 'zonas_acceso', options: 'zones' },
  { key: 'departamento', label: 'Departamentos', plural: 'Departamentos', field: 'departamentos_acceso', options: 'departments' },
];
const locationSearch = reactive({ division: '', zona: '', departamento: '' });
const selectedLocationTypes = computed(() =>
  locationTypes.filter((type) => form.tipos_acceso_ubicacion.includes(type.key))
);
const assignableRoles = computed(() => roles.value.filter((role) =>
  role.activo
  && ['ADMIN', 'CONSULTA'].includes(role.nombre.toUpperCase())
  && (
    canManageLocationAccess.value
    || role.nombre.toUpperCase() === 'CONSULTA'
    || role.id === items.value.find((item) => item.id === editingId.value)?.rol?.id
  )
));
const permissionOptions = [
  { key: 'dashboard', label: 'Dashboard' },
  { key: 'dispositivos', label: 'Dispositivos' },
  { key: 'sims', label: 'SIMs' },
  { key: 'zonas', label: 'Inventario' },
  { key: 'usuarios', label: 'Usuarios' },
];
const isConsultaRole = computed(() => assignableRoles.value.some(
  (role) => role.id === Number(form.rol_id) && role.nombre.toUpperCase() === 'CONSULTA'
));
const filtered = computed(() => items.value.filter((item) =>
  `${item.username} ${item.email} ${item.first_name} ${item.last_name}`.toLowerCase().includes(query.value.toLowerCase())
));

watch(isConsultaRole, (isConsulta) => {
  if (isConsulta) {
    // Consulta siempre ve todos los módulos, aunque no se editen casillas manualmente.
    for (const permission of permissionOptions) {
      form.permisos[permission.key] = true;
    }
  }
});

async function load() {
  loading.value = true;
  loadError.value = '';
  try {
    // Roles y usuarios se cargan juntos para mantener consistente el selector de asignación.
    const locationOptions = canManageLocationAccess.value
      ? api.get('/usuarios/location-options/')
      : Promise.resolve({ data: { divisions: [], zones: [], departments: [] } });
    const [users, roleData, locationData] = await Promise.all([
      api.get('/usuarios/'),
      api.get('/roles/').catch(() => ({ data: [] })),
      locationOptions,
    ]);
    items.value = Array.isArray(users.data) ? users.data : users.data.results || [];
    roles.value = Array.isArray(roleData.data) ? roleData.data : roleData.data.results || [];
    divisions.value = locationData.data.divisions || [];
    zones.value = locationData.data.zones || [];
    departments.value = locationData.data.departments || [];
    lastSync.value = new Date().toLocaleTimeString('es-MX', { hour: '2-digit', minute: '2-digit', hour12: true });
    const defaultRole = assignableRoles.value.find((role) => role.nombre.toUpperCase() === 'ADMIN')
      || assignableRoles.value.find((role) => role.nombre.toUpperCase() === 'CONSULTA');
    if (!editing.value && defaultRole) form.rol_id = defaultRole.id;
    if (!editing.value && !canManageLocationAccess.value) form.perfil = 'PERSONALIZADO';
  } catch (error) {
    console.error(error);
    items.value = [];
    loadError.value = error.response?.status === 401
      ? 'Tu sesión no está autenticada.'
      : 'No fue posible cargar los usuarios.';
  } finally {
    loading.value = false;
  }
}

function toggleAccessType(typeKey, enabled) {
  const type = locationTypes.find((item) => item.key === typeKey);
  if (!type) return;
  if (enabled) {
    if (!form.tipos_acceso_ubicacion.includes(typeKey)) {
      form.tipos_acceso_ubicacion.push(typeKey);
    }
    return;
  }
  form.tipos_acceso_ubicacion = form.tipos_acceso_ubicacion.filter((item) => item !== typeKey);
  form[type.field] = [];
  locationSearch[typeKey] = '';
}

function toggleLocation(typeKey, locationId, selected) {
  const type = locationTypes.find((item) => item.key === typeKey);
  if (!type) return;
  const selectedIds = new Set(form[type.field]);
  if (selected) selectedIds.add(Number(locationId));
  else selectedIds.delete(Number(locationId));
  form[type.field] = [...selectedIds].sort((left, right) => left - right);
}

function changeProfile() {
  form.divisiones_acceso = [];
  form.zonas_acceso = [];
  form.departamentos_acceso = [];
  form.tipos_acceso_ubicacion = [];
  Object.assign(locationSearch, { division: '', zona: '', departamento: '' });
}

function setProfileLocation(type, value) {
  const id = value === '' ? null : Number(value);
  form.divisiones_acceso = type === 'division' && Number.isInteger(id) ? [id] : [];
  form.zonas_acceso = [];
  form.departamentos_acceso =
    type === 'departamento' && Number.isInteger(id) ? [id] : [];
}

function onDirectoryAuthChange() {
  if (form.dir_activo) form.password = '';
}

function formatLocationOption(typeKey, location) {
  if (typeKey === 'zona') return `${location.nombre} · ${location.division_nombre}`;
  if (typeKey === 'departamento') {
    if (location.zona_id === null || location.zona_id === undefined) {
      return `${location.nombre} · Sin zona asignada`;
    }
    return `${location.nombre} · ${location.division_nombre} › ${location.zona_nombre}`;
  }
  return location.nombre;
}

function filteredLocations(type) {
  const options = {
    divisions: divisions.value,
    zones: zones.value,
    departments: departments.value,
  }[type.options] || [];
  const search = locationSearch[type.key].trim().toLowerCase();
  return options.filter((location) =>
    formatLocationOption(type.key, location).toLowerCase().includes(search)
  );
}

function reset() {
  Object.assign(form, {
    username: '',
    email: '',
    first_name: '',
    last_name: '',
    password: '',
    dir_activo: false,
    rol_id: roleId(canManageLocationAccess.value ? 'ADMIN' : 'CONSULTA'),
    perfil: canManageLocationAccess.value ? '' : 'PERSONALIZADO',
    activo: true,
    permisos: { dashboard: true, dispositivos: true, sims: true, usuarios: true, zonas: true },
    tipos_acceso_ubicacion: [],
    divisiones_acceso: [],
    zonas_acceso: [],
    departamentos_acceso: [],
  });
  Object.assign(locationSearch, { division: '', zona: '', departamento: '' });
  editing.value = false;
  editingId.value = null;
  originalDirActivo.value = false;
  saveError.value = '';
}

function edit(item) {
  editing.value = true;
  editingId.value = item.id;
  saveError.value = '';
  Object.assign(form, {
    username: item.username,
    email: item.email,
    first_name: item.first_name || '',
    last_name: item.last_name || '',
    password: '',
    dir_activo: item.dir_activo === true,
    rol_id: item.rol?.id || roleId('ADMIN'),
    perfil: item.perfil || 'PERSONALIZADO',
    activo: item.activo,
    permisos: {
      dashboard: false,
      dispositivos: false,
      sims: false,
      usuarios: false,
      zonas: false,
      ...(item.permisos || {}),
    },
    divisiones_acceso: (item.divisiones_acceso || []).map(Number),
    zonas_acceso: (item.zonas_acceso || []).map(Number),
    departamentos_acceso: (item.departamentos_acceso || []).map(Number),
    tipos_acceso_ubicacion: [],
  });
  originalDirActivo.value = item.dir_activo === true;
  form.tipos_acceso_ubicacion = locationTypes
    .filter((type) => form[type.field].length)
    .map((type) => type.key);
  Object.assign(locationSearch, { division: '', zona: '', departamento: '' });
}

function visiblePermissions(item) {
  return permissionOptions.filter((permission) => item.permisos?.[permission.key] === true);
}

function locationLabel(item) {
  if (item.perfil === 'NACIONAL') return 'Acceso nacional · todas las ubicaciones';
  const groups = locationTypes
    .map((type) => {
      const options = {
        divisions: divisions.value,
        zones: zones.value,
        departments: departments.value,
      }[type.options];
      const names = (item[type.field] || [])
        .map((id) => options.find((location) => location.id === id))
        .filter(Boolean)
        .map((location) => formatLocationOption(type.key, location));
      return names.length ? `${type.label}: ${names.join(', ')}` : '';
    })
    .filter(Boolean);
  return groups.length
    ? `Acceso: ${groups.join(' · ')}`
    : 'Sin ubicación asignada · sin acceso geográfico';
}

function roleId(name) {
  return roles.value.find((role) => role.nombre.toUpperCase() === name)?.id || null;
}

function roleLabel(name) {
  const normalized = name?.toUpperCase();
  if (normalized === 'CONSULTA') return 'Consulta (solo lectura)';
  if (normalized === 'ADMIN') return 'Administrador';
  return name || 'Administrador';
}

function profileLabel(profile) {
  return ({
    NACIONAL: 'Nacional',
    DIVISIONAL: 'Divisional',
    AREA: 'Área',
    PERSONALIZADO: 'Personalizado',
  })[profile] || 'Personalizado';
}

async function save() {
  if (!form.dir_activo && passwordRequired.value && !form.password.trim()) {
    saveError.value = 'La contraseña es obligatoria para una cuenta local.';
    return;
  }
  if (canManageLocationAccess.value && !form.perfil) {
    saveError.value = 'Selecciona un perfil geográfico.';
    return;
  }
  if (form.perfil === 'DIVISIONAL' && form.divisiones_acceso.length !== 1) {
    saveError.value = 'Selecciona una división para el perfil Divisional.';
    return;
  }
  if (form.perfil === 'AREA' && form.departamentos_acceso.length !== 1) {
    saveError.value = 'Selecciona un departamento para el perfil Área.';
    return;
  }
  const incompleteType = form.perfil === 'PERSONALIZADO'
    ? selectedLocationTypes.value.find((type) => !form[type.field].length)
    : null;
  if (incompleteType) {
    saveError.value = `Selecciona al menos una ubicación para ${incompleteType.plural.toLowerCase()}.`;
    return;
  }
  const isEditingSelf = editingId.value === auth.user?.id;
  const removingOwnUsersAccess = isEditingSelf && !form.permisos.usuarios;
  // Evita que una cuenta se deje sin administración accidentalmente; el backend sigue validando.
  if (removingOwnUsersAccess && !window.confirm('Te estás quitando el acceso a Usuarios a ti mismo. ¿Seguro?')) return;

  loading.value = true;
  saveError.value = '';
  try {
    const payload = {
      username: form.username,
      email: form.email,
      first_name: form.first_name,
      last_name: form.last_name,
      dir_activo: form.dir_activo,
      activo: form.activo,
      rol_id: form.rol_id,
      permisos: { ...form.permisos },
    };
    if (canManageLocationAccess.value) {
      payload.perfil = form.perfil;
      payload.divisiones_acceso = [...form.divisiones_acceso];
      payload.zonas_acceso = [...form.zonas_acceso];
      payload.departamentos_acceso = [...form.departamentos_acceso];
    }
    if (form.password) payload.password = form.password;

    if (editingId.value) await api.patch(`/usuarios/${editingId.value}/`, payload);
    else await api.post('/usuarios/', payload);

    if (isEditingSelf) await auth.fetchCurrentUser();
    reset();
    if (!removingOwnUsersAccess) await load();
  } catch (error) {
    console.error(error.response?.data || error);
    saveError.value = JSON.stringify(error.response?.data || 'Error al guardar');
  } finally {
    loading.value = false;
  }
}

async function remove(item) {
  if (!window.confirm(`¿Eliminar a ${item.email || item.username}? Esta acción no se puede deshacer.`)) return;
  try {
    await api.delete(`/usuarios/${item.id}/`);
    await load();
  } catch (error) {
    console.error(error);
    window.alert('No se pudo eliminar el usuario.');
  }
}

onMounted(load);
</script>
<style scoped>
.crud-page{width:100%}.page-header{display:flex;justify-content:space-between;align-items:center;margin-bottom:22px}.eyebrow{text-transform:uppercase;letter-spacing:.12em;font-size:.7rem;color:#64748b;margin:0 0 6px}h2{margin:0;font-size:2rem}.primary-btn,.secondary-btn,.edit-btn,.delete-btn{border:0;border-radius:10px;padding:10px 14px;font-weight:700}.primary-btn{background:#1E9B48;color:#fff}.secondary-btn{background:#fff;border:1px solid #cbd5e1}.grid-layout{display:grid;grid-template-columns:1fr 1.2fr;gap:20px}.panel{background:#fff;border:1px solid #e2e8f0;border-radius:16px;padding:20px}.panel h3{margin-top:0}.panel form{display:flex;flex-direction:column;gap:12px}input,select{width:100%;padding:.8rem;border:1px solid #dbe2ed;border-radius:10px}.actions-row,.row-actions{display:flex;gap:10px;align-items:center}.list{display:flex;flex-direction:column;gap:10px;margin-top:12px}.item-row{display:flex;justify-content:space-between;gap:12px;padding:12px;background:#f8fafc;border-radius:10px}.item-row small{display:block;color:#64748b}.edit-btn{background:#e0f2fe;color:#167A39}.delete-btn{background:#fee2e2;color:#b91c1c}@media(max-width:840px){.grid-layout{grid-template-columns:1fr}}

.crud-page { gap: 18px; padding: 24px; border: 1px solid #DCE3EE; border-radius: 12px; background: linear-gradient(180deg, #F4F6FA, #EDF0F7); }
.page-header { margin-bottom: 0; padding-bottom: 16px; border-bottom: 1px solid #DCE3EE; }
.page-header h2 { color: #121A2B; font-size: 2rem; font-weight: 800; letter-spacing: -0.02em; }
.eyebrow { color: #1E9B48; font-weight: 800; font-size: 0.85rem; }
.primary-btn { background: #1E9B48; border-radius: 7px; box-shadow: 0 7px 14px rgba(0, 127, 95, 0.18); }
.primary-btn:hover { background: #167A39; }
.grid-layout { gap: 16px; }
.panel { padding: 20px; border-color: #DCE3EE; border-radius: 10px; box-shadow: 0 6px 18px rgba(0, 67, 49, 0.05); }
.panel h3 { color: #121A2B; }
.panel form input:focus, .panel form select:focus, .panel > input:focus { border-color: #008f68; box-shadow: 0 0 0 0.18rem rgba(0,143,104,0.12); outline: 0; }
.panel input, .panel select { border-color: #DCE3EE; border-radius: 7px; background: #F4F6FA; }
.item-row { border: 1px solid #DCE3EE; border-radius: 8px; background: #F4F6FA; }
.edit-btn { background: #E6F6EC; color: #167A39; border-radius: 7px; }
.delete-btn { border-radius: 7px; }
.save-error { margin: 0; color: #b42318; font-size: 0.8rem; }
.user-row-info { min-width: 0; }
.permission-list { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 9px; }
.permission-list span { padding: 4px 8px; border: 1px solid #C7D3E8; border-radius: 4px; background: #E6F6EC; color: #167A39; font-size: 0.68rem; font-weight: 800; }
.role-lock { display: flex; flex-direction: column; gap: 5px; padding: 11px 12px; border: 1px solid #DCE3EE; border-radius: 7px; background: #F4F6FA; }
.role-lock span, .field-label { color: #5B6B82; font-size: 0.72rem; font-weight: 800; letter-spacing: 0.06em; text-transform: uppercase; }
.role-lock strong { color: #121A2B; }
.location-access { display: grid; gap: 12px; min-width: 0; margin: 0; padding: 13px; border: 1px solid #DCE3EE; border-radius: 9px; background: #F8FAFC; }
.location-access legend { float: none; width: auto; margin: 0; padding: 0 5px; color: #5B6B82; font-size: 0.72rem; font-weight: 800; letter-spacing: 0.06em; text-transform: uppercase; }
.location-help { margin: -5px 0 0; color: #64748b; font-size: 0.78rem; }
.access-type-list { display: flex; flex-wrap: wrap; gap: 8px; }
.access-type-list label, .location-options label { display: flex; align-items: flex-start; gap: 8px; margin: 0; color: #243247; font-size: 0.82rem; cursor: pointer; }
.access-type-list label { align-items: center; padding: 7px 9px; border: 1px solid #DCE3EE; border-radius: 7px; background: #fff; }
.location-picker { display: grid; gap: 7px; min-width: 0; }
.location-search-label { display: grid; gap: 5px; color: #5B6B82; font-size: 0.72rem; font-weight: 800; }
.location-search-label input { width: 100%; padding: 8px 10px; border: 1px solid #DCE3EE; border-radius: 7px; background: #fff; font: inherit; }
.location-options { display: grid; max-height: 190px; gap: 7px; overflow-y: auto; padding: 9px; border: 1px solid #DCE3EE; border-radius: 7px; background: #fff; }
.location-options input, .access-type-list input { width: auto; flex: 0 0 auto; margin: 2px 0 0; accent-color: #1E9B48; }
.location-options span { min-width: 0; line-height: 1.4; overflow-wrap: anywhere; }
.location-options small { color: #64748b; }
.permissions { display: flex; flex-direction: column; gap: 8px; padding: 12px; border: 1px solid #DCE3EE; border-radius: 7px; background: #fff; }
.permissions .field-label { margin-bottom: 2px; }
.permissions label { display: flex; align-items: center; gap: 8px; color: #121A2B; font-size: 0.88rem; }
.permissions input { width: auto; }
.topbar-actions { display: flex; align-items: center; gap: 12px; }
.sync-state { display: inline-flex; align-items: center; gap: 7px; color: #15803d; font-size: 0.78rem; font-weight: 700; white-space: nowrap; padding: 8px 10px; border: 1px solid #DCE3EE; border-radius: 7px; background: #F4F6FA; }
.sync-state i { width: 8px; height: 8px; display: inline-block; border-radius: 50%; background: #22c55e; box-shadow: 0 0 0 4px rgba(34, 197, 94, 0.12); }
.sync-state.syncing i { background: #f59e0b; }
.sync-state.failed { color: #dc2626; }
.sync-state.failed i { background: #ef4444; }
.users-heading { display: flex; align-items: center; gap: 14px; }
.users-title-icon, .panel-icon { display: grid; place-items: center; flex: 0 0 auto; width: 42px; height: 42px; border-radius: 10px; color: #1E9B48; background: #E6F6EC; font-size: 1.35rem; }
.users-heading h2 { margin: 0; }
.page-caption { margin: 5px 0 0; color: #5B6B82; font-size: 0.78rem; }
.panel-heading { display: flex; align-items: center; gap: 12px; margin-bottom: 16px; }
.panel-heading .panel-icon { width: 36px; height: 36px; font-size: 1.1rem; }
.panel-heading h3 { margin: 0; }
.panel-intro { margin: 4px 0 0; color: #5B6B82; font-size: 0.76rem; }
.user-count { display: grid; place-items: center; min-width: 24px; height: 24px; margin-left: auto; padding: 0 7px; border-radius: 999px; color: #1E9B48; background: #E6F6EC; font-size: 0.76rem; font-weight: 800; }
.form-columns { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
.user-search { margin-bottom: 12px; }
.user-row-info { flex: 1; min-width: 0; }
.user-avatar { display: grid; place-items: center; flex: 0 0 auto; width: 38px; height: 38px; border-radius: 10px; color: #1E9B48; background: #E6F6EC; font-weight: 800; }
.user-row-info strong { color: #121A2B; }
.user-row-info small { color: #5B6B82; }
.assigned-location { margin-top: 5px; color: #1E9B48 !important; font-weight: 700; }
.user-status { padding: 6px 9px; border-radius: 5px; font-size: 0.72rem; font-weight: 800; white-space: nowrap; }
.user-status.active { color: #1E9B48; background: #E6F6EC; }
.user-status.inactive { color: #b42318; background: #fff0ee; }
.users-list-panel .item-row { align-items: center; padding: 13px; }
.users-list-panel .edit-btn, .users-list-panel .delete-btn { width: 30px; padding: 8px 0; font-size: 1rem; line-height: 1; }
.users-list-panel .edit-btn { background: #E6F6EC; color: #167A39; }
.users-list-panel .delete-btn { background: #fff0ee; color: #b42318; }
.ui-icon { width: 18px; height: 18px; stroke-width: 1.8; flex: 0 0 auto; }
.users-list-panel .ui-icon { width: 16px; height: 16px; }
.user-status { display: inline-flex; align-items: center; gap: 5px; }
.status-icon { width: 14px; height: 14px; }
.directory-toggle { display: flex; align-items: flex-start; gap: 10px; padding: 11px 12px; border: 1px solid #DCE3EE; border-radius: 7px; background: #fff; cursor: pointer; }
.directory-toggle input { width: auto; margin: 3px 0 0; accent-color: #1E9B48; }
.directory-toggle span, .password-field { display: grid; gap: 5px; }
.directory-toggle strong, .password-field span { color: #243247; font-size: .82rem; }
.directory-toggle small, .password-field small, .directory-warning { color: #64748b; font-size: .75rem; }
.password-field input { width: 100%; }
.directory-warning { margin: -5px 0 0; padding: 10px; border: 1px solid #F3D28B; border-radius: 7px; background: #FFFBEB; color: #92400E; }

@media (max-width: 640px) {
  .crud-page { padding: 16px 12px; }
  .page-header h2 { font-size: 1.55rem; }
  .page-header, .item-row { align-items: flex-start; flex-direction: column; }
  .row-actions { width: 100%; flex-wrap: wrap; }
  .form-columns { grid-template-columns: 1fr; }
  .users-list-panel .item-row { align-items: flex-start; flex-wrap: wrap; }
  .user-status { margin-left: 50px; }
}
</style>