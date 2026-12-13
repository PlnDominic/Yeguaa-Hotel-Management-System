import React, { createContext, useState, useEffect, useContext } from 'react';
import supabase from '../supabaseClient';
import { useUser } from './UserContext';
import toast from 'react-hot-toast';

const InventoryContext = createContext();

export const useInventory = () => useContext(InventoryContext);

export const InventoryProvider = ({ children }) => {
  const { user } = useUser();
  const [inventoryItems, setInventoryItems] = useState([]);
  const [categories, setCategories] = useState([]);
  const [suppliers, setSuppliers] = useState([]);
  const [transactions, setTransactions] = useState([]);
  const [purchaseOrders, setPurchaseOrders] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);
  const [lowStockItems, setLowStockItems] = useState([]);

  // Fetch all inventory items
  const fetchInventoryItems = async () => {
    try {
      const { data, error } = await supabase
        .from('inventory_items')
        .select('*, inventory_categories(id, name)')
        .order('name');

      if (error) throw error;
      const live = (data || []).filter((i) => i.is_active !== false);
      setInventoryItems(live);
      return live;
    } catch (error) {
      console.error('Error fetching inventory items:', error);
      setError(error.message);
      toast.error('Failed to fetch inventory data from server');
      return [];
    } finally {
      setLoading(false);
    }
  };

  // Fetch all categories
  const fetchCategories = async () => {
    try {
      const { data, error } = await supabase
        .from('inventory_categories')
        .select('*')
        .order('name');

      if (error) throw error;
      setCategories(data || []);
      return data;
    } catch (error) {
      console.error('Error fetching categories:', error);
      setError(error.message);
      return [];
    } finally {
      setLoading(false);
    }
  };

  // Fetch all transactions
  const fetchTransactions = async () => {
    try {
      const { data, error } = await supabase
        .from('inventory_transactions')
        .select('*, item:item_id(name, sku)')
        .order('transaction_date', { ascending: false });

      if (error) throw error;
      setTransactions(data || []);
      return data;
    } catch (error) {
      console.error('Error fetching transactions:', error);
      setError(error.message);
      return [];
    } finally {
      setLoading(false);
    }
  };

  // Add a new inventory item
  const addInventoryItem = async (itemData) => {
    try {

      const { data, error } = await supabase
        .from('inventory_items')
        .insert([itemData])
        .select('*, inventory_categories(id, name)')
        .single();

      if (error) throw error;

      setInventoryItems(prev => [...prev, data]);
      toast.success('Item added successfully');
      return { data, error: null };
    } catch (error) {
      console.error('Error adding inventory item:', error);
      setError(error.message);
      toast.error(`Failed to add item: ${error.message}`);
      return { data: null, error };
    } finally {
      setLoading(false);
    }
  };

  // Update an existing inventory item
  const updateInventoryItem = async (id, { current_stock, unit_cost, ...itemData }) => {
    try {

      const { data, error } = await supabase
        .from('inventory_items')
        .update(itemData)
        .eq('id', id)
        .select('*, inventory_categories(id, name)')
        .single();

      if (error) throw error;

      setInventoryItems(prev => prev.map(item => item.id === id ? data : item));
      toast.success('Item updated successfully');
      return { data, error: null };
    } catch (error) {
      console.error('Error updating inventory item:', error);
      setError(error.message);
      toast.error(`Failed to update item: ${error.message}`);
      return { data: null, error };
    } finally {
      setLoading(false);
    }
  };

  // Remove an inventory item. An item nobody ever used is deleted; one with history (stock counts, purchases, recipes...) is archived
  // so that history stays intact. The database decides which.
  const deleteInventoryItem = async (id) => {
    try {
      const { data, error } = await supabase.rpc('inventory_remove_item', { p_id: id });
      if (error) throw error;
      setInventoryItems(prev => prev.filter(item => item.id !== id));
      toast.success(data === 'archived' ? 'Item archived: it has history, so it is hidden from lists but its records are kept.' : 'Item deleted successfully');
      return { error: null, result: data };
    } catch (error) {
      console.error('Error deleting inventory item:', error);
      setError(error.message);
      toast.error(`Could not remove item: ${error.message}`);
      return { error };
    } finally {
      setLoading(false);
    }
  };

  // Admin/manager shortcut: write off remaining stock (posted to the ledger and
  // audited) and remove the item in one step.
  const writeOffAndRemoveInventoryItem = async (id, reason) => {
    try {
      const { data, error } = await supabase.rpc('inventory_writeoff_and_remove', { p_id: id, p_reason: reason });
      if (error) throw error;
      setInventoryItems(prev => prev.filter(item => item.id !== id));
      const v = Number(data?.value_written_off || 0).toFixed(2);
      toast.success(`${data?.outcome === 'archived' ? 'Item archived' : 'Item deleted'}. Stock written off: GHS ${v}`);
      return { error: null, result: data };
    } catch (error) {
      console.error('Error writing off inventory item:', error);
      toast.error(`Could not write off and remove: ${error.message}`);
      return { error };
    }
  };

  // Add a new category
  const addCategory = async (categoryData) => {
    try {

      const { data, error } = await supabase
        .from('inventory_categories')
        .insert([categoryData])
        .select()
        .single();

      if (error) throw error;

      setCategories(prev => [...prev, data]);
      toast.success('Category added successfully');
      return { data, error: null };
    } catch (error) {
      console.error('Error adding category:', error);
      setError(error.message);
      toast.error(`Failed to add category: ${error.message}`);
      return { data: null, error };
    } finally {
      setLoading(false);
    }
  };

  // Update an existing category
  const updateCategory = async (id, categoryData) => {
    try {

      const { data, error } = await supabase
        .from('inventory_categories')
        .update(categoryData)
        .eq('id', id)
        .select()
        .single();

      if (error) throw error;

      setCategories(prev => prev.map(cat => cat.id === id ? data : cat));
      toast.success('Category updated successfully');
      return { data, error: null };
    } catch (error) {
      console.error('Error updating category:', error);
      setError(error.message);
      toast.error(`Failed to update category: ${error.message}`);
      return { data: null, error };
    } finally {
      setLoading(false);
    }
  };

  // Delete a category
  const deleteCategory = async (id) => {
    try {

      const { error } = await supabase
        .from('inventory_categories')
        .delete()
        .eq('id', id);

      if (error) throw error;

      setCategories(prev => prev.filter(cat => cat.id !== id));
      toast.success('Category deleted successfully');
      return { error: null };
    } catch (error) {
      console.error('Error deleting category:', error);
      setError(error.message);
      toast.error(`Failed to delete category: ${error.message}`);
      return { error };
    } finally {
      setLoading(false);
    }
  };

  // Add a new transaction
  const addTransaction = async (transactionData) => {
    try {

      const { data, error } = await supabase
        .from('inventory_transactions')
        .insert([{
          item_id: transactionData.item_id,
          transaction_type: transactionData.transaction_type,
          quantity: transactionData.quantity,
          reference_number: transactionData.reference_number,
          notes: transactionData.notes,
          department_name: transactionData.department_name
        }])
        .select('*, item:item_id(name, sku)')
        .single();

      if (error) throw error;

      setTransactions(prev => [data, ...prev]);

      await fetchInventoryItems();

      toast.success('Transaction added successfully');
      return { data, error: null };
    } catch (error) {
      console.error('Error adding transaction:', error);
      setError(error.message);
      toast.error(`Failed to add transaction: ${error.message}`);
      return { data: null, error };
    } finally {
      setLoading(false);
    }
  };

  // Check for low stock items
  const checkLowStockItems = () => {
    const lowStock = inventoryItems.filter(item =>
      item.current_stock <= item.reorder_point
    );
    setLowStockItems(lowStock);
  };

  // Initialize data on mount
  useEffect(() => {
    const initializeData = async () => {
      await Promise.all([
        fetchInventoryItems(),
        fetchCategories(),
        fetchTransactions()
      ]);
    };

    initializeData();
  }, [user]);

  // Check for low stock whenever inventory items change
  useEffect(() => {
    checkLowStockItems();
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, [inventoryItems]);

  const value = {
    // State
    inventoryItems,
    categories,
    suppliers,
    transactions,
    purchaseOrders,
    loading,
    error,
    lowStockItems,

    // Functions
    fetchInventoryItems,
    addInventoryItem,
    updateInventoryItem,
    deleteInventoryItem,
    writeOffAndRemoveInventoryItem,
    fetchCategories,
    addCategory,
    updateCategory,
    deleteCategory,
    fetchTransactions,
    addTransaction,
    checkLowStockItems,

    // Department Stock Functions
    fetchDepartmentStock: async (departmentName) => {
      try {
        const { data, error } = await supabase
          .from('department_stock')
          .select('*, item:item_id(*)')
          .eq('department_name', departmentName);

        if (error) throw error;
        return data || [];
      } catch (error) {
        console.error('Error fetching department stock:', error);
        toast.error('Failed to fetch department stock');
        return [];
      } finally {
        setLoading(false);
      }
    },

    transferStock: async (transferData) => {
      // transferData: { item_id, quantity, from_location, to_location, notes }
      try {

        const { error } = await supabase.rpc('transfer_inventory_stock', {
          p_item: transferData.item_id,
          p_quantity: transferData.quantity,
          p_from: transferData.from_location,
          p_to: transferData.to_location,
          p_note: transferData.notes || null
        });
        if (error) throw error;

        await fetchInventoryItems();
        toast.success('Stock transferred successfully');
        return { success: true };
      } catch (error) {
        console.error('Error transferring stock:', error);
        toast.error(`Transfer failed: ${error.message}`);
        return { success: false, error };
      } finally {
        setLoading(false);
      }
    },

    processStockUsage: async (usageData) => {
      try {
        if (!usageData.length) return { success: true };
        const { error } = await supabase.from('inventory_transactions').insert(usageData.map(usage => ({
          item_id: usage.inventory_item_id,
          transaction_type: 'sale',
          quantity: usage.quantity,
          department_name: usage.department_name,
          notes: 'Usage for ' + usage.reference
        })));
        if (error) throw error;
        return { success: true };
      } catch (error) {
        console.error('Error processing stock usage:', error);
        toast.error('Unable to deduct order stock. ' + error.message);
        return { success: false, error };
      } finally {
        setLoading(false);
      }
    }
  };

  return (
    <InventoryContext.Provider value={value}>
      {children}
    </InventoryContext.Provider>
  );
};

export default InventoryContext;
