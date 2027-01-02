// Report History on the Reports page. Every row keeps its whole file as a data: URI (often over 1 MB each), so the list
// must never select the file columns: asking for all of them at once is too big for the database to answer, and the
// page then looks as if no report was ever generated. The file is fetched for one report, when it is opened or downloaded.
export const REPORT_LIST_COLUMNS = 'id, name, date, type, format, generated_by, filename';

export const fetchReportList = async (client) => {
  const { data, error } = await client
    .from('reports')
    .select(REPORT_LIST_COLUMNS)
    .order('created_at', { ascending: false });
  if (error) throw error;
  return data || [];
};

export const fetchReportFile = async (client, id) => {
  const { data, error } = await client
    .from('reports')
    .select('file_content, preview_data')
    .eq('id', id)
    .single();
  if (error) throw error;
  return { fileContent: data?.file_content || null, previewData: data?.preview_data || null };
};
