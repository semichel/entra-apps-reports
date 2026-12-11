const EntraExcelColumns = ['Application', 'Notes', 'AppId', 'ServicePrincipalId', 'RegistrationId', 'OwnerSource', 'OwnerId', 'OwnerName', 'OwnerAccount', 'EmployeeId', 'UserEmail', 'ContactMatchStatus'];

function EntraExcelData(tests, statistics = []) {
    const failures = tests.flatMap(test => test.ExcelRows || []).filter(row => row.Status === 'FAIL');
    const applications = tests.flatMap(test => test.ExcelAppRows || []);
    const checks = [...new Set([...statistics.map(item => item.Check), ...failures.map(row => row.Check)])].filter(Boolean).sort();
    const columns = [...EntraExcelColumns, ...checks.map(check => 'Fail: ' + check)];
    const groups = new Map();
    for (const item of [...applications, ...failures]) {
        const key = JSON.stringify(EntraExcelColumns.map(column => item[column] ?? ''));
        if (!groups.has(key)) {
            const row = Object.fromEntries(EntraExcelColumns.map(column => [column, item[column]]));
            row.UserEmail ||= 'Not found';
            groups.set(key, row);
        }
        if (item.Check && item.Status === 'FAIL') {
            const row = groups.get(key);
            const column = 'Fail: ' + item.Check;
            const details = [item.AppliesTo ? `FAIL (${item.AppliesTo})` : 'FAIL'];
            if (item.ActionSummary) details.push(item.ActionSummary);
            if (item.Evidence && item.Evidence !== item.ActionSummary) details.push(`Evidence: ${item.Evidence}`);
            row[column] = row[column] ? `${row[column]}\n\n${details.join('\n')}` : details.join('\n');
        }
    }
    return { columns, rows: [...groups.values()] };
}

function EntraExcelText(rows, columns) {
    const cell = value => {
        const text = String(value ?? '').replace(/[\t\r\n]/g, ' ');
        return /^[\s]*[=+@-]/.test(text) ? "'" + text : text;
    };
    return [columns, ...rows.map(row => columns.map(column => row[column]))]
        .map(row => row.map(cell).join('\t')).join('\r\n');
}

function EntraExcelExport() {
    const { selectedTenant } = cs();
    const [message, setMessage] = y.useState('');
    const { columns, rows } = EntraExcelData(selectedTenant.Tests, selectedTenant.CheckStatistics);
    const copy = async () => {
        try {
            await navigator.clipboard.writeText(EntraExcelText(rows, columns));
            setMessage('Copied. Format column J (EmployeeId) as Text in Excel to preserve leading zeros, then paste at A1.');
        } catch {
            setMessage('Copy failed. Allow clipboard access in your browser and try again.');
        }
    };
    const h = z.jsx;
    return h('div', { children: [
        h('div', { className: 'mb-6 flex items-center justify-between', children: [
            h('h1', { className: 'text-2xl font-semibold text-gray-900 dark:text-white', children: 'Excel' }),
            h(Q9, { variant: 'primary', onClick: copy, disabled: !rows.length, children: 'Copy to Excel' })
        ] }),
        h('p', { className: 'mb-4 text-sm', children: 'Each failure column contains the issue and evidence for that check. In Excel, filter the column with Text Filters → Begins With → FAIL.' }),
        h('p', { role: 'status', className: 'mb-4 text-sm', children: message || `${rows.length} application / owner rows.` }),
        rows.length ? h('div', { className: 'overflow-x-auto rounded-md border border-gray-200 dark:border-gray-700', children:
            h('table', { className: 'entra-excel-table min-w-full border-collapse text-left text-sm text-gray-600 dark:text-gray-300', children: [
                h('thead', { className: 'bg-gray-50 text-xs text-gray-700 dark:bg-gray-800 dark:text-gray-300', children:
                    h('tr', { children: columns.map(column => h('th', { scope: 'col', className: 'border-b border-gray-200 p-2 dark:border-gray-700', children: column }, column)) })
                }),
                h('tbody', { children: rows.map((row, index) => h('tr', { className: 'border-b border-gray-200 bg-white dark:border-gray-700 dark:bg-gray-900', children:
                    columns.map(column => h('td', { className: 'p-2' + (column.startsWith('Fail: ') && row[column] ? ' entra-excel-failure' : ''), children: row[column] ?? '' }, column))
                }, index)) })
            ] })
        }) : h('p', { children: 'No applications to export.' })
    ] });
}
