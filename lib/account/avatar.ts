export const PROFILE_AVATAR_BUCKET = 'profile-avatars'
export const PROFILE_AVATAR_TTL_SECONDS = 3600

type AvatarStorage = {
  list(path: string, options?: { limit?: number }): Promise<{
    data: Array<{ name: string }> | null
    error: unknown
  }>
  createSignedUrl(path: string, expiresIn: number): Promise<{
    data: { signedUrl: string } | null
    error: unknown
  }>
}

/** Do not ask Storage to sign a path that has no object; missing avatars are normal. */
export async function getProfileAvatarUrl(storage: AvatarStorage, userId: string): Promise<string> {
  try {
    const { data: files, error: listError } = await storage.list(userId, { limit: 10 })
    if (listError || !files?.some(file => file.name === 'avatar')) return ''
    const { data, error } = await storage.createSignedUrl(
      `${userId}/avatar`,
      PROFILE_AVATAR_TTL_SECONDS,
    )
    return error ? '' : data?.signedUrl ?? ''
  } catch {
    return ''
  }
}
