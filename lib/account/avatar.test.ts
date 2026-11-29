import { describe, expect, it, vi } from 'vitest'
import { getProfileAvatarUrl, PROFILE_AVATAR_TTL_SECONDS } from './avatar'

function storage(files: Array<{name:string}> | null, listError: unknown = null, signedUrl = 'https://signed.example/avatar', signError: unknown = null) {
  return {
    list: vi.fn().mockResolvedValue({ data: files, error: listError }),
    createSignedUrl: vi.fn().mockResolvedValue({ data: signError ? null : { signedUrl }, error: signError }),
  }
}

describe('profile avatar URL lookup', () => {
  it('does not request a signed URL when the avatar object is absent', async () => {
    const api = storage([])
    expect(await getProfileAvatarUrl(api, 'user-1')).toBe('')
    expect(api.list).toHaveBeenCalledWith('user-1', { limit: 10 })
    expect(api.createSignedUrl).not.toHaveBeenCalled()
  })

  it('signs only the existing avatar object', async () => {
    const api = storage([{ name: 'avatar' }])
    expect(await getProfileAvatarUrl(api, 'user-1')).toBe('https://signed.example/avatar')
    expect(api.createSignedUrl).toHaveBeenCalledWith('user-1/avatar', PROFILE_AVATAR_TTL_SECONDS)
  })

  it('falls back to initials if listing or signing fails', async () => {
    const listFailure = storage(null, new Error('storage unavailable'))
    expect(await getProfileAvatarUrl(listFailure, 'user-1')).toBe('')
    expect(listFailure.createSignedUrl).not.toHaveBeenCalled()

    const signFailure = storage([{ name: 'avatar' }], null, '', new Error('sign failed'))
    expect(await getProfileAvatarUrl(signFailure, 'user-1')).toBe('')
  })

  it('does not turn transient storage exceptions into a profile page failure', async () => {
    const api = {
      list: vi.fn().mockRejectedValue(new Error('network')),
      createSignedUrl: vi.fn(),
    }
    expect(await getProfileAvatarUrl(api, 'user-1')).toBe('')
    expect(api.createSignedUrl).not.toHaveBeenCalled()
  })
})
