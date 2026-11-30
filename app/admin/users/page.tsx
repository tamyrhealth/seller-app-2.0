'use client';

import { useEffect, useState } from 'react';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import { supabase } from '@/lib/supabaseClient';
import { useAuth } from '@/lib/auth';
import type { Profile } from '@/lib/types';
import type { City } from '@/lib/types';

export default function AdminUsersPage() {
  const { session } = useAuth();
  const [createForm, setCreateForm] = useState({
    email: '',
    password: '',
    display_name: '',
    role: 'seller' as Profile['role'],
    city_id: '',
  });
  const [resetUserId, setResetUserId] = useState('');
  const [resetPassword, setResetPassword] = useState('');
  const [profiles, setProfiles] = useState<Profile[]>([]);
  const [cities, setCities] = useState<City[]>([]);
  const [loading, setLoading] = useState(true);
  const [showLinkForm, setShowLinkForm] = useState(false);
  const [editProfile, setEditProfile] = useState<Profile | null>(null);
  const [linkForm, setLinkForm] = useState({
    user_id: '',
    display_name: '',
    role: 'seller' as Profile['role'],
    city_id: '',
    is_active: true,
    can_cancel_orders: false,
    can_create_transfers: false,
    can_manage_transfers: false,
  });
  const [editForm, setEditForm] = useState({
    display_name: '',
    role: 'seller' as Profile['role'],
    city_id: '',
    is_active: true,
    can_cancel_orders: false,
    can_create_transfers: false,
    can_manage_transfers: false,
  });

  async function load() {
    const { data } = await supabase
      .from('profiles')
      .select('*')
      .order('display_name');
    setProfiles(data || []);
    setLoading(false);
  }

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- initial profile list
    void load();
    supabase.from('cities').select('*').then(({ data }) => setCities(data || []));
  }, []);

  async function handleLink() {
    if (!linkForm.user_id.trim() || !linkForm.display_name.trim()) {
      alert('Введите user_id и display_name');
      return;
    }

    const linkPayload: Record<string, unknown> = {
      id: linkForm.user_id,
      display_name: linkForm.display_name,
      role: linkForm.role,
      city_id: linkForm.city_id || null,
      is_active: linkForm.is_active,
    };
    if (linkForm.role === 'manager') {
      linkPayload.can_cancel_orders = linkForm.can_cancel_orders;
      linkPayload.can_create_transfers = linkForm.can_create_transfers;
      linkPayload.can_manage_transfers = linkForm.can_manage_transfers;
    }

    const { error } = await supabase.from('profiles').upsert(linkPayload, { onConflict: 'id' });

    if (error) {
      if (
        error.message.includes('can_cancel_orders') ||
        error.message.includes('can_create_transfers') ||
        error.message.includes('can_manage_transfers') ||
        error.message.includes('manager') ||
        error.message.includes('profiles_role_check')
      ) {
        alert('Сначала примените SQL этапа 5.1, затем назначьте роль manager.');
      } else {
        alert(error.message);
      }
      return;
    }

    setLinkForm({
      user_id: '',
      display_name: '',
      role: 'seller',
      city_id: '',
      is_active: true,
      can_cancel_orders: false,
      can_create_transfers: false,
      can_manage_transfers: false,
    });
    setShowLinkForm(false);
    load();
  }

  async function handleEdit() {
    if (!editProfile) return;

    const editPayload: Record<string, unknown> = {
      display_name: editForm.display_name,
      role: editForm.role,
      city_id: editForm.city_id || null,
      is_active: editForm.is_active,
    };
    if (editForm.role === 'manager') {
      editPayload.can_cancel_orders = editForm.can_cancel_orders;
      editPayload.can_create_transfers = editForm.can_create_transfers;
      editPayload.can_manage_transfers = editForm.can_manage_transfers;
    }

    const { error } = await supabase.from('profiles').update(editPayload).eq('id', editProfile.id);

    if (error) {
      if (
        error.message.includes('can_cancel_orders') ||
        error.message.includes('can_create_transfers') ||
        error.message.includes('can_manage_transfers') ||
        error.message.includes('manager') ||
        error.message.includes('profiles_role_check')
      ) {
        alert('Сначала примените SQL этапа 5.1, затем назначьте роль manager.');
      } else {
        alert(error.message);
      }
      return;
    }

    setEditProfile(null);
    load();
  }

  async function handleCreateUser() {
    if (!session?.access_token) {
      alert('Нет сессии');
      return;
    }
    const res = await fetch('/api/admin/users/create', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${session.access_token}`,
      },
      body: JSON.stringify(createForm),
    });
    const json = (await res.json()) as { ok?: boolean; message?: string };
    if (!res.ok || !json.ok) {
      alert(json.message || 'Ошибка создания');
      return;
    }
    setCreateForm({ email: '', password: '', display_name: '', role: 'seller', city_id: '' });
    load();
  }

  async function handleResetPassword() {
    if (!session?.access_token) {
      alert('Нет сессии');
      return;
    }
    const res = await fetch('/api/admin/users/reset-password', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${session.access_token}`,
      },
      body: JSON.stringify({ user_id: resetUserId, password: resetPassword }),
    });
    const json = (await res.json()) as { ok?: boolean; message?: string };
    if (!res.ok || !json.ok) {
      alert(json.message || 'Ошибка смены пароля');
      return;
    }
    setResetUserId('');
    setResetPassword('');
    alert('Пароль обновлён');
  }

  const cityMap = new Map(cities.map((c) => [c.id, c.name]));
  const activeCities = cities.filter((c) => c.is_active !== false);
  function citiesForSelect(currentCityId?: string | null) {
    if (currentCityId && !activeCities.some((c) => c.id === currentCityId)) {
      const current = cities.find((c) => c.id === currentCityId);
      return current ? [...activeCities, current] : activeCities;
    }
    return activeCities;
  }

  return (
    <Protected role="admin">
      <div className="min-h-screen bg-white">
        <NavAdmin />
        <div className="p-4">
          <h1 className="text-2xl font-bold mb-4 text-gray-900">Продавцы и пользователи</h1>

          <div className="mb-4 p-4 bg-green-50 rounded-lg space-y-2">
            <p className="text-sm font-medium text-gray-900">Создать аккаунт (без Dashboard)</p>
            <input className="w-full px-3 py-2 border rounded" placeholder="Email" value={createForm.email} onChange={(e) => setCreateForm({ ...createForm, email: e.target.value })} />
            <input className="w-full px-3 py-2 border rounded" placeholder="Пароль (от 8 символов)" type="password" value={createForm.password} onChange={(e) => setCreateForm({ ...createForm, password: e.target.value })} />
            <input className="w-full px-3 py-2 border rounded" placeholder="Имя" value={createForm.display_name} onChange={(e) => setCreateForm({ ...createForm, display_name: e.target.value })} />
            <select className="w-full px-3 py-2 border rounded" value={createForm.role} onChange={(e) => setCreateForm({ ...createForm, role: e.target.value as Profile['role'] })}>
              <option value="seller">Продавец</option>
              <option value="manager">Менеджер</option>
              <option value="admin">Админ</option>
            </select>
            <select className="w-full px-3 py-2 border rounded" value={createForm.city_id} onChange={(e) => setCreateForm({ ...createForm, city_id: e.target.value })}>
              <option value="">Город</option>
              {citiesForSelect().map((c) => (
                <option key={c.id} value={c.id}>{c.name}</option>
              ))}
            </select>
            <button type="button" className="px-4 py-2 bg-green-700 text-white rounded-lg" onClick={() => void handleCreateUser()}>Создать пользователя</button>
            <p className="text-sm font-medium text-gray-900 pt-2">Сменить пароль</p>
            <input className="w-full px-3 py-2 border rounded" placeholder="User ID" value={resetUserId} onChange={(e) => setResetUserId(e.target.value)} />
            <input className="w-full px-3 py-2 border rounded" placeholder="Новый пароль" type="password" value={resetPassword} onChange={(e) => setResetPassword(e.target.value)} />
            <button type="button" className="px-4 py-2 bg-blue-700 text-white rounded-lg" onClick={() => void handleResetPassword()}>Обновить пароль</button>
          </div>

          <button
            onClick={() => setShowLinkForm(true)}
            className="px-4 py-2 bg-green-600 text-white rounded-lg mb-4"
          >
            Привязать пользователя
          </button>

          {showLinkForm && (
            <div className="bg-gray-100 rounded-lg p-4 mb-4">
              <h2 className="font-bold mb-2 text-gray-900">Привязать пользователя</h2>
                <input
                placeholder="User ID (UUID из auth.users)"
                value={linkForm.user_id}
                onChange={(e) => setLinkForm({ ...linkForm, user_id: e.target.value })}
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              />
              <input
                placeholder="Display name"
                value={linkForm.display_name}
                onChange={(e) => setLinkForm({ ...linkForm, display_name: e.target.value })}
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              />
              <select
                value={linkForm.role}
                onChange={(e) =>
                  setLinkForm({
                    ...linkForm,
                    role: e.target.value as Profile['role'],
                  })
                }
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              >
                <option value="seller">Продавец</option>
                <option value="manager">Менеджер</option>
                <option value="admin">Админ</option>
              </select>
              <select
                value={linkForm.city_id}
                onChange={(e) => setLinkForm({ ...linkForm, city_id: e.target.value })}
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              >
                <option value="">Без города</option>
                {citiesForSelect().map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}
                  </option>
                ))}
              </select>
              <label className="flex items-center gap-2 mb-2 text-gray-900">
                <input
                  type="checkbox"
                  checked={linkForm.is_active}
                  onChange={(e) => setLinkForm({ ...linkForm, is_active: e.target.checked })}
                />
                Активен
              </label>
              {linkForm.role === 'manager' && (
                <>
                  <label className="flex items-center gap-2 mb-2 text-gray-900">
                    <input
                      type="checkbox"
                      checked={linkForm.can_cancel_orders}
                      onChange={(e) => setLinkForm({ ...linkForm, can_cancel_orders: e.target.checked })}
                    />
                    Разрешить отмену заказов
                  </label>
                  <label className="flex items-center gap-2 mb-2 text-gray-900">
                    <input
                      type="checkbox"
                      checked={linkForm.can_create_transfers}
                      onChange={(e) => setLinkForm({ ...linkForm, can_create_transfers: e.target.checked })}
                    />
                    Разрешить создание перемещений
                  </label>
                  <label className="flex items-center gap-2 mb-2 text-gray-900">
                    <input
                      type="checkbox"
                      checked={linkForm.can_manage_transfers}
                      onChange={(e) => setLinkForm({ ...linkForm, can_manage_transfers: e.target.checked })}
                    />
                    Разрешить полное управление перемещениями
                  </label>
                </>
              )}
              <div className="flex gap-2">
                <button
                  onClick={handleLink}
                  className="px-4 py-2 bg-blue-600 text-white rounded-lg"
                >
                  Сохранить
                </button>
                <button
                  onClick={() => setShowLinkForm(false)}
                  className="px-4 py-2 bg-gray-300 text-gray-900 rounded-lg"
                >
                  Отмена
                </button>
              </div>
            </div>
          )}

          {editProfile && (
            <div className="bg-gray-100 rounded-lg p-4 mb-4">
              <h2 className="font-bold mb-2 text-gray-900">Редактирование профиля</h2>
              <input
                placeholder="Display name"
                value={editForm.display_name}
                onChange={(e) => setEditForm({ ...editForm, display_name: e.target.value })}
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              />
              <select
                value={editForm.role}
                onChange={(e) =>
                  setEditForm({ ...editForm, role: e.target.value as Profile['role'] })
                }
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              >
                <option value="seller">Продавец</option>
                <option value="manager">Менеджер</option>
                <option value="admin">Админ</option>
              </select>
              <select
                value={editForm.city_id}
                onChange={(e) => setEditForm({ ...editForm, city_id: e.target.value })}
                className="w-full px-3 py-2 border border-gray-300 rounded mb-2 bg-white text-gray-900"
              >
                <option value="">Без города</option>
                {citiesForSelect(editForm.city_id).map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}{c.is_active === false ? ' (скрыт)' : ''}
                  </option>
                ))}
              </select>
              <label className="flex items-center gap-2 mb-2 text-gray-900">
                <input
                  type="checkbox"
                  checked={editForm.is_active}
                  onChange={(e) => setEditForm({ ...editForm, is_active: e.target.checked })}
                />
                Активен
              </label>
              {editForm.role === 'manager' && (
                <>
                  <label className="flex items-center gap-2 mb-2 text-gray-900">
                    <input
                      type="checkbox"
                      checked={editForm.can_cancel_orders}
                      onChange={(e) => setEditForm({ ...editForm, can_cancel_orders: e.target.checked })}
                    />
                    Разрешить отмену заказов
                  </label>
                  <label className="flex items-center gap-2 mb-2 text-gray-900">
                    <input
                      type="checkbox"
                      checked={editForm.can_create_transfers}
                      onChange={(e) => setEditForm({ ...editForm, can_create_transfers: e.target.checked })}
                    />
                    Разрешить создание перемещений
                  </label>
                  <label className="flex items-center gap-2 mb-2 text-gray-900">
                    <input
                      type="checkbox"
                      checked={editForm.can_manage_transfers}
                      onChange={(e) => setEditForm({ ...editForm, can_manage_transfers: e.target.checked })}
                    />
                    Разрешить полное управление перемещениями
                  </label>
                </>
              )}
              <div className="flex gap-2">
                <button
                  onClick={handleEdit}
                  className="px-4 py-2 bg-blue-600 text-white rounded-lg"
                >
                  Сохранить
                </button>
                <button
                  onClick={() => setEditProfile(null)}
                  className="px-4 py-2 bg-gray-300 text-gray-900 rounded-lg"
                >
                  Отмена
                </button>
              </div>
            </div>
          )}

          {loading ? (
            <p className="text-gray-900">Загрузка...</p>
          ) : (
            <div className="space-y-2">
              {profiles.map((p) => (
                <div
                  key={p.id}
                  className="flex flex-col gap-2 sm:flex-row sm:justify-between sm:items-center p-4 bg-gray-100 rounded-lg"
                >
                  <div>
                    <p className="font-medium text-gray-900">
                      {p.display_name || p.id.slice(0, 8)} · {p.role}
                    </p>
                    <p className="text-sm text-gray-600">
                      ID: {p.id.slice(0, 8)}... · Город: {cityMap.get(p.city_id || '') || '-'}
                      {!p.is_active && ' · Неактивен'}
                    </p>
                  </div>
                  <button
                    onClick={() => {
                      setEditProfile(p);
                      setEditForm({
                        display_name: p.display_name || '',
                        role: p.role,
                        city_id: p.city_id || '',
                        is_active: p.is_active ?? true,
                        can_cancel_orders: p.can_cancel_orders === true,
                        can_create_transfers: p.can_create_transfers === true,
                        can_manage_transfers: p.can_manage_transfers === true,
                      });
                    }}
                    className="shrink-0 self-start px-3 py-1 bg-blue-600 text-white rounded text-sm"
                  >
                    Редактировать
                  </button>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </Protected>
  );
}
