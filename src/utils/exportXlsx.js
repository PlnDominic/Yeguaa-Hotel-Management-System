import writeExcelFile from 'write-excel-file/browser';

// Write-only Excel export. sheets: [{ name, rows: any[][], widths?: number[] }]
export const downloadXlsx = async (filename, sheets) => {
  const cell = (v) => (v === undefined || v === '' ? null : v);
  await writeExcelFile(sheets.map(({ name, rows, widths }) => ({
    sheet: name,
    data: rows.map((row) => row.map(cell)),
    ...(widths ? { columns: widths.map((width) => ({ width })) } : {}),
  }))).toFile(filename);
};
