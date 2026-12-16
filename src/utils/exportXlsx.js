import writeExcelFile from 'write-excel-file/browser';

// Write-only Excel export. sheets: [{ name, rows: any[][], widths?: number[] }]
const toWorkbook = (sheets) => {
  const cell = (v) => (v === undefined || v === '' ? null : v);
  return writeExcelFile(sheets.map(({ name, rows, widths }) => ({
    sheet: name,
    data: rows.map((row) => row.map(cell)),
    ...(widths ? { columns: widths.map((width) => ({ width })) } : {}),
  })));
};

export const downloadXlsx = async (filename, sheets) => {
  await toWorkbook(sheets).toFile(filename);
};

// The same workbook as a Blob, for saving or keeping a copy.
export const xlsxBlob = (sheets) => toWorkbook(sheets).toBlob();
