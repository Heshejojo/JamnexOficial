<template>
  <div class="releases-page">
    <header class="page-header">
      <div>
        <p class="eyebrow">Administración móvil</p>
        <h2>Actualizaciones</h2>
        <p class="page-caption">Publica una APK para que los dispositivos registrados puedan descargarla.</p>
      </div>
      <div class="topbar-actions">
        <span class="sync-state" :class="{ syncing: loading, failed: loadError }">
          <i></i>{{ loadError ? 'Sin conexión' : loading ? 'Sincronizando' : `Actualizado ${lastSync}` }}
        </span>
        <button class="primary-btn" type="button" :disabled="loading" @click="loadReleases">Actualizar</button>
      </div>
    </header>

    <p v-if="loadError" class="message error" role="alert">{{ loadError }}</p>
    <p v-if="success" class="message success" role="status">{{ success }}</p>

    <div class="release-layout">
      <section class="panel publish-panel">
        <div class="panel-heading">
          <span class="panel-icon"><Upload class="ui-icon" aria-hidden="true" /></span>
          <div>
            <h3>Publicar nueva versión</h3>
            <p class="panel-intro">Usa un código de versión mayor al de la publicación actual.</p>
          </div>
        </div>

        <form class="release-form" @submit.prevent="publish">
          <div class="form-columns">
            <label>
              <span>Código de versión</span>
              <input v-model.number="form.version_code" type="number" min="1" step="1" required />
            </label>
            <label>
              <span>Versión visible</span>
              <input v-model.trim="form.version_name" maxlength="32" placeholder="1.1.13" required />
            </label>
          </div>
          <label>
            <span>Archivo APK</span>
            <input
              type="file"
              ref="apkInput"
              accept=".apk,application/vnd.android.package-archive"
              required
              @change="selectApk"
            />
            <small v-if="form.apk">{{ form.apk.name }} · {{ formatSize(form.apk.size) }}</small>
            <small v-else>Máximo 100 MB.</small>
          </label>
          <label>
            <span>Notas de la versión <small>(opcional)</small></span>
            <textarea v-model.trim="form.release_notes" rows="4" maxlength="5000" placeholder="Mejoras y correcciones incluidas..." />
          </label>
          <p v-if="formError" class="message error" role="alert">{{ formError }}</p>
          <button class="primary-btn publish-btn" type="submit" :disabled="publishing">
            {{ publishing ? 'Publicando…' : 'Publicar actualización' }}
          </button>
        </form>

        <p class="security-note">
          Android solicitará confirmación para instalar. La APK debe conservar el mismo identificador y firma que la app instalada.
        </p>
      </section>

      <section class="panel releases-panel">
        <div class="panel-heading">
          <span class="panel-icon"><PackageCheck class="ui-icon" aria-hidden="true" /></span>
          <div>
            <h3>Versiones publicadas</h3>
            <p class="panel-intro">{{ releases.length }} {{ releases.length === 1 ? 'versión registrada' : 'versiones registradas' }}</p>
          </div>
        </div>
        <div v-if="!releases.length && !loading" class="empty-state">Todavía no hay versiones publicadas.</div>
        <article v-for="release in releases" :key="release.id" class="release-row">
          <div class="release-heading">
            <div>
              <strong>Jamnex {{ release.version_name }}</strong>
              <small>Build {{ release.version_code }} · {{ formatDate(release.created_at) }}</small>
            </div>
            <span class="release-state" :class="{ active: release.is_active }">
              {{ release.is_active ? 'Publicada' : 'Anterior' }}
            </span>
          </div>
          <p v-if="release.release_notes" class="release-notes">{{ release.release_notes }}</p>
          <div class="release-meta">
            <span>{{ formatSize(release.file_size) }}</span>
            <code>SHA-256 {{ release.sha256 }}</code>
          </div>
        </article>
      </section>
    </div>
  </div>
</template>

<script setup>
import { onMounted, reactive, ref } from 'vue';
import { PackageCheck, Upload } from '@lucide/vue';
import api from '../services/api';

const releases = ref([]);
const loading = ref(false);
const publishing = ref(false);
const loadError = ref('');
const formError = ref('');
const success = ref('');
const lastSync = ref('nunca');
const apkInput = ref(null);
const form = reactive({
  version_code: null,
  version_name: '',
  release_notes: '',
  apk: null,
});

onMounted(loadReleases);

async function loadReleases() {
  loading.value = true;
  loadError.value = '';
  try {
    const { data } = await api.get('/mobile/releases/');
    releases.value = Array.isArray(data) ? data : data.results || [];
    lastSync.value = new Date().toLocaleTimeString('es-MX', { hour: '2-digit', minute: '2-digit' });
  } catch (error) {
    loadError.value = errorMessage(error, 'No fue posible cargar las versiones.');
  } finally {
    loading.value = false;
  }
}

function selectApk(event) {
  form.apk = event.target.files?.[0] || null;
  formError.value = '';
}

async function publish() {
  formError.value = '';
  success.value = '';
  if (!form.apk || !form.apk.name.toLowerCase().endsWith('.apk')) {
    formError.value = 'Selecciona un archivo con extensión .apk.';
    return;
  }

  const body = new FormData();
  body.append('version_code', String(form.version_code));
  body.append('version_name', form.version_name);
  body.append('release_notes', form.release_notes);
  body.append('apk', form.apk);

  publishing.value = true;
  try {
    await api.post('/mobile/releases/', body, { timeout: 600000 });
    success.value = 'La actualización se publicó correctamente.';
    form.version_code = null;
    form.version_name = '';
    form.release_notes = '';
    form.apk = null;
    if (apkInput.value) apkInput.value.value = '';
    await loadReleases();
  } catch (error) {
    formError.value = errorMessage(error, 'No fue posible publicar la APK.');
  } finally {
    publishing.value = false;
  }
}

function errorMessage(error, fallback) {
  const data = error.response?.data;
  if (typeof data === 'string') return data;
  if (data?.detail) return data.detail;
  if (data && typeof data === 'object') {
    const messages = Object.values(data).flat().filter((message) => typeof message === 'string');
    if (messages.length) return messages.join(' ');
  }
  return fallback;
}

function formatSize(bytes) {
  if (!Number.isFinite(Number(bytes))) return 'Tamaño desconocido';
  return `${(Number(bytes) / 1024 / 1024).toFixed(2)} MB`;
}

function formatDate(value) {
  return value ? new Date(value).toLocaleString('es-MX') : 'Fecha desconocida';
}
</script>

<style scoped>
.release-layout { display: grid; grid-template-columns: minmax(300px, .85fr) minmax(360px, 1.15fr); gap: 18px; align-items: start; }
.panel { padding: 20px; border: 1px solid #E1E7F0; border-radius: 12px; background: #fff; box-shadow: 0 8px 24px rgba(30, 48, 77, .05); }
.panel-heading { display: flex; align-items: center; gap: 12px; margin-bottom: 20px; }
.panel-icon { display: grid; width: 40px; height: 40px; flex: 0 0 40px; place-items: center; border-radius: 10px; background: #EAF2FF; color: #2456A6; }
.ui-icon { width: 20px; height: 20px; }
.panel-heading h3 { margin: 0; color: #17243A; font-size: 1rem; }
.panel-intro { margin: 4px 0 0; color: #718096; font-size: .78rem; }
.release-form { display: grid; gap: 15px; }
.release-form label { display: grid; gap: 6px; color: #53647C; font-size: .72rem; font-weight: 800; letter-spacing: .04em; text-transform: uppercase; }
.release-form label small { color: #7A8799; font-size: .7rem; font-weight: 500; letter-spacing: 0; text-transform: none; }
.release-form input, .release-form textarea { width: 100%; padding: 10px 11px; border: 1px solid #D7DFEA; border-radius: 7px; color: #1D2A3D; font: inherit; letter-spacing: normal; text-transform: none; }
.release-form input:focus, .release-form textarea:focus { outline: 2px solid rgba(52, 109, 199, .16); border-color: #5686CD; }
.form-columns { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
.publish-btn { width: 100%; }
.security-note { margin: 17px 0 0; padding: 11px 12px; border-radius: 8px; background: #FFF7E8; color: #78551B; font-size: .75rem; line-height: 1.5; }
.message { margin: 0 0 14px; padding: 10px 12px; border-radius: 7px; font-size: .82rem; }
.error { background: #FFF0F0; color: #A92E35; }
.success { background: #EAF8F0; color: #23734A; }
.releases-panel { min-height: 170px; }
.release-row { padding: 14px 0; border-top: 1px solid #E8EDF4; }
.release-heading { display: flex; justify-content: space-between; gap: 12px; align-items: flex-start; }
.release-heading strong, .release-heading small { display: block; }
.release-heading strong { color: #1D2A3D; font-size: .9rem; }
.release-heading small { margin-top: 4px; color: #7A8799; font-size: .72rem; }
.release-state { padding: 4px 8px; border-radius: 20px; background: #EEF1F5; color: #64748B; font-size: .68rem; font-weight: 800; }
.release-state.active { background: #E7F7EE; color: #25754A; }
.release-notes { margin: 12px 0; color: #53647C; font-size: .8rem; white-space: pre-wrap; }
.release-meta { display: grid; gap: 7px; color: #718096; font-size: .7rem; }
.release-meta code { overflow-wrap: anywhere; color: #526179; font-size: .65rem; }
.empty-state { padding: 24px 8px; color: #7A8799; text-align: center; font-size: .82rem; }
@media (max-width: 900px) { .release-layout { grid-template-columns: 1fr; } }
@media (max-width: 560px) { .form-columns { grid-template-columns: 1fr; } .panel { padding: 15px; } }
</style>
