import React, { useEffect, useState } from 'react';

interface UserEntry {
  id: number;
  name: string;
  submittedByEmail: string;
  createdAt: string;
}

export default function App() {
  const [userEmail, setUserEmail] = useState<string>('');
  const [name, setName] = useState<string>('');
  const [entries, setEntries] = useState<UserEntry[]>([]);
  const [loading, setLoading] = useState<boolean>(true);
  const [submitting, setSubmitting] = useState<boolean>(false);
  const [error, setError] = useState<string | null>(null);

  const loadData = async () => {
    try {
      setError(null);
      const [meRes, namesRes] = await Promise.all([
        fetch('/api/me'),
        fetch('/api/names'),
      ]);

      if (meRes.ok) {
        const meData = await meRes.json();
        setUserEmail(meData.email);
      }

      if (namesRes.ok) {
        const namesData = await namesRes.json();
        setEntries(namesData);
      } else {
        throw new Error('Failed to load submitted names.');
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : 'An unexpected error occurred.');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    loadData();
  }, []);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return;

    setSubmitting(true);
    setError(null);

    try {
      const res = await fetch('/api/names', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: name.trim() }),
      });

      if (!res.ok) {
        const errData = await res.json().catch(() => ({}));
        throw new Error(errData.error || 'Failed to submit name.');
      }

      const created: UserEntry = await res.json();
      setEntries((prev) => [created, ...prev]);
      setName('');
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Submission failed.');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <main style={{ maxWidth: 640, margin: '2rem auto', fontFamily: 'system-ui, sans-serif', padding: '0 1rem' }}>
      <header style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '1.5rem' }}>
        <h1 style={{ margin: 0 }}>Name Collector</h1>
        {userEmail && (
          <div style={{ fontSize: '0.875rem', color: '#555' }}>
            Signed in as <strong>{userEmail}</strong>{' '}
            (<a href="/.auth/logout" style={{ color: '#0067b8' }}>Sign out</a>)
          </div>
        )}
      </header>

      <form onSubmit={handleSubmit} style={{ display: 'flex', gap: '0.5rem', marginBottom: '1.5rem' }}>
        <input
          type="text"
          value={name}
          onChange={(e) => setName(e.target.value)}
          placeholder="Enter a name..."
          maxLength={100}
          required
          disabled={submitting}
          style={{ flex: 1, padding: '0.6rem', fontSize: '1rem', borderRadius: 4, border: '1px solid #ccc' }}
        />
        <button
          type="submit"
          disabled={submitting || !name.trim()}
          style={{
            padding: '0.6rem 1.2rem',
            fontSize: '1rem',
            backgroundColor: '#0067b8',
            color: '#fff',
            border: 'none',
            borderRadius: 4,
            cursor: submitting ? 'not-allowed' : 'pointer',
          }}
        >
          {submitting ? 'Saving...' : 'Submit'}
        </button>
      </form>

      {error && (
        <div style={{ padding: '0.75rem', marginBottom: '1rem', backgroundColor: '#fde7e9', color: '#a80000', borderRadius: 4 }}>
          {error}
        </div>
      )}

      {loading ? (
        <p>Loading entries...</p>
      ) : entries.length === 0 ? (
        <p style={{ color: '#666' }}>No names submitted yet. Be the first!</p>
      ) : (
        <table style={{ width: '100%', borderCollapse: 'collapse', textAlign: 'left' }}>
          <thead>
            <tr style={{ borderBottom: '2px solid #e1e1e1' }}>
              <th style={{ padding: '0.5rem' }}>Name</th>
              <th style={{ padding: '0.5rem' }}>Submitted By</th>
              <th style={{ padding: '0.5rem' }}>Date</th>
            </tr>
          </thead>
          <tbody>
            {entries.map((entry) => (
              <tr key={entry.id} style={{ borderBottom: '1px solid #f0f0f0' }}>
                <td style={{ padding: '0.5rem', fontWeight: 500 }}>{entry.name}</td>
                <td style={{ padding: '0.5rem', color: '#555' }}>{entry.submittedByEmail}</td>
                <td style={{ padding: '0.5rem', color: '#777', fontSize: '0.875rem' }}>
                  {new Date(entry.createdAt).toLocaleString()}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </main>
  );
}
