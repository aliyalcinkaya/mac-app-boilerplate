import { notify } from './notice';
import { ask, type Photo } from './protocol';
import { t } from './texts';

export const photosIn = (data: DataTransfer | null) => [...(data?.files ?? [])].filter((file) => file.type.startsWith('image/'));
export const mediaIn = (files: Iterable<File> | undefined) => [...(files ?? [])].filter((file) => /^(?:image|video|audio)\//.test(file.type));

function base64(file: File) {
  return new Promise<string>((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(',')[1] ?? '');
    reader.onerror = () => reject(reader.error);
    reader.readAsDataURL(file);
  });
}

async function reported(read: () => Promise<Photo[]>): Promise<Photo[]> {
  const { note } = photos;
  try {
    const found = (await read()) ?? [];
    if (!found.length || photos.note === note) return found;
  } catch (error) {
    console.warn('photo:', error);
  }
  notify(t('photoFailed'));
  return [];
}

/** The app keeps the photos, films and sounds; the document only holds where they are. */
export const photos = {
  canSave: true,
  /** The note on screen. What comes after another one was opened belongs to neither. */
  note: '',
  pick: (kind: 'photo' | 'video' = 'photo') => reported(() => ask<Photo[], 'pickPhotos'>('pickPhotos', { kind })),
  save: (files: File[], from: 'drop' | 'paste' = 'paste') =>
    reported(async () => {
      const saved: Photo[] = [];
      for (const file of files) if (file.type.startsWith('image/')) saved.push(await ask<Photo, 'savePhoto'>('savePhoto', { type: file.type, name: file.name, data: await base64(file) }));
      // A film can be larger than a page can hold, so the app copies it from where it is.
      const names = files.filter((file) => !file.type.startsWith('image/')).map((file) => file.name);
      return names.length ? [...saved, ...(await ask<Photo[], 'saveFiles'>('saveFiles', { from, names }))] : saved;
    }),
};
